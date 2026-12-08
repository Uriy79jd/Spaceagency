import simd
import Foundation

/// Every dimension of Ren's expendable two-stage stainless rocket (Falcon 9 proportions, Starship steel).
/// Metres. All geometry in StackMesh is derived from these, so sim values can be dropped in later.
/// Vehicle frame: origin = centre of the booster's aft heat-shield plane (bottom of the booster barrel), +Y up.
/// The fairing seam runs along ±Z; fairing half A is the +X half, half B the −X half.
/// Mirrored 1:1 by Tools/StackPreview/stack_geom.py (keep the two in step).
struct StackMeshConfig {
    // shared
    var radius: Float = 3.0                 // Ø6 m booster, S2 and fairing
    var weldPitch: Float = 1.83             // stainless ring height between circumferential welds
    var weldBead: Float = 0.022             // weld bead minor radius
    // booster
    var boosterBodyHeight: Float = 45.0     // heat shield (y = 0) to the top of the barrel
    var interstageHeight: Float = 5.0       // stainless interstage on top of the barrel (stays with the booster)
    var engineExitDiameter: Float = 1.31    // Raptor 3 nozzle exit
    var engineRingRadius: Float = 2.05      // centre of the 8 outer engines
    var engineRingCount: Int = 8
    var engineMountY: Float = 0.9           // gimbal-block top of each engine, above the heat shield
    var racewayWidth: Float = 0.34
    var racewayDepth: Float = 0.18
    var boosterRCSHeight: Float = 3.0       // cold-gas RCS pods, measured up from the interstage base
    // second stage
    var s2Height: Float = 14.0
    var rvacExitDiameter: Float = 2.5
    var rvacHeight: Float = 4.2             // gimbal-block top to nozzle exit
    var rvacMountY: Float = 0.75            // gimbal-block top, above the S2 base
    var s2RCSY: Float = 12.6                // RCS pods, above the S2 base
    // fairing
    var fairingHeight: Float = 13.0
    var fairingCylinderHeight: Float = 4.5  // straight barrel before the tangent ogive
    var fairingNoseRadius: Float = 0.3      // blunted tip
    var fairingThickness: Float = 0.04
    var fairingSeamGap: Float = 0.006       // radians removed each side of the split → visible seam line
    // payload
    var adapterHeight: Float = 1.66
    var adapterBaseRadius: Float = 1.4
    var adapterTopRadius: Float = 0.18
    var bananaLength: Float = 0.20          // chord length, real size
    var bananaRadius: Float = 0.018         // max cross-section radius
    var bananaCurve: Float = 0.035          // sagitta of the curve

    static let standard = StackMeshConfig()

    // derived (vehicle frame)
    var engineScale: Float { (engineExitDiameter / 2) / RaptorMesh.exitRadius }
    var interstageBase: Float { boosterBodyHeight }
    var s2Base: Float { boosterBodyHeight + interstageHeight }
    var s2Top: Float { s2Base + s2Height }
    var fairingTip: Float { s2Top + fairingHeight }
    var engineExitY: Float { engineMountY - RaptorMesh.height * engineScale }
    /// Engine gimbal-block positions: index 0 = centre, 1...8 = ring.
    var enginePositions: [Vec3] {
        var p: [Vec3] = [Vec3(0, engineMountY, 0)]
        for i in 0..<engineRingCount {
            let a = Float(i) / Float(engineRingCount) * 2 * .pi
            p.append(Vec3(engineRingRadius * sinf(a), engineMountY, engineRingRadius * cosf(a)))
        }
        return p
    }
}

/// One separable piece of the vehicle: its meshes in its own local space (origin = its pivot) and where that
/// pivot sits in the vehicle frame when stacked. Render with `vehicleWorld * restTransform * animation`.
struct StackComponent {
    var name: String
    var parts: [MeshPart]
    var doubleSided: Bool
    var restTransform: float4x4
}

struct StackModel {
    var config: StackMeshConfig
    var booster: StackComponent
    var engines: [StackComponent]      // 0 = centre, 1...8 = ring (pivot = gimbal-block top)
    var interstage: StackComponent     // includes the booster's cold-gas RCS pods
    var s2: StackComponent
    var rvac: StackComponent           // pivot = gimbal-block top
    var fairingA: StackComponent       // +X half, pivot = base hinge on its outer edge
    var fairingB: StackComponent       // −X half
    var payloadAdapter: StackComponent
    var banana: StackComponent

    var all: [StackComponent] { [booster] + engines + [interstage, s2, rvac, fairingA, fairingB, payloadAdapter, banana] }
}

enum StackMesh {

    // MARK: materials
    static let stainless = Material(baseColor: Vec3(0.74, 0.73, 0.71), metallic: 1.0, roughness: 0.27, kind: .brushed)
    static let stainlessDark = Material(baseColor: Vec3(0.58, 0.57, 0.55), metallic: 1.0, roughness: 0.33, kind: .brushed)
    static let weld = Material(baseColor: Vec3(0.62, 0.58, 0.52), metallic: 1.0, roughness: 0.38, kind: .brushed)
    static let heatShield = Material(baseColor: Vec3(0.06, 0.06, 0.065), metallic: 0.1, roughness: 0.7, kind: .paint)
    static let rcsPanelSteel = Material(baseColor: Vec3(0.52, 0.51, 0.49), metallic: 1.0, roughness: 0.38, kind: .brushed)
    static let portBlack = Material(baseColor: Vec3(0.025, 0.025, 0.028), metallic: 0.2, roughness: 0.65, kind: .paint)
    static let bananaYellow = Material(baseColor: Vec3(0.93, 0.76, 0.12), metallic: 0.0, roughness: 0.55)
    static let bananaBrown = Material(baseColor: Vec3(0.28, 0.18, 0.07), metallic: 0.0, roughness: 0.7)

    static func build(_ c: StackMeshConfig = .standard) -> StackModel {
        let engineParts = scaledRaptor(c.engineScale)
        var engines: [StackComponent] = []
        for (i, p) in c.enginePositions.enumerated() {
            engines.append(StackComponent(name: i == 0 ? "engineCentre" : "engineRing\(i)", parts: engineParts, doubleSided: false,
                                       restTransform: float4x4(translation: p)))
        }
        let s2Origin = Vec3(0, c.s2Base, 0)
        return StackModel(
            config: c,
            booster: StackComponent(name: "booster", parts: booster(c), doubleSided: false, restTransform: matrix_identity_float4x4),
            engines: engines,
            interstage: StackComponent(name: "interstage", parts: interstage(c), doubleSided: false,
                                    restTransform: float4x4(translation: Vec3(0, c.interstageBase, 0))),
            s2: StackComponent(name: "s2", parts: secondStage(c), doubleSided: false, restTransform: float4x4(translation: s2Origin)),
            rvac: StackComponent(name: "rvac", parts: rvac(c), doubleSided: false,
                              restTransform: float4x4(translation: s2Origin + Vec3(0, c.rvacMountY, 0))),
            fairingA: StackComponent(name: "fairingA", parts: fairingHalf(c, side: 1), doubleSided: true,
                                  restTransform: float4x4(translation: fairingHinge(c, side: 1))),
            fairingB: StackComponent(name: "fairingB", parts: fairingHalf(c, side: -1), doubleSided: true,
                                  restTransform: float4x4(translation: fairingHinge(c, side: -1))),
            payloadAdapter: StackComponent(name: "payloadAdapter", parts: payloadAdapter(c), doubleSided: false,
                                        restTransform: float4x4(translation: Vec3(0, c.s2Top, 0))),
            banana: StackComponent(name: "banana", parts: banana(c), doubleSided: false,
                                restTransform: float4x4(translation: Vec3(0, c.s2Top + c.adapterHeight + c.bananaRadius, 0))))
    }

    /// Fairing hinge point in the vehicle frame: on the outer skin at the fairing base, side +1 = half A (+X).
    static func fairingHinge(_ c: StackMeshConfig, side: Float) -> Vec3 { Vec3(side * c.radius, c.s2Top, 0) }

    /// Local rotation that swings a fairing half open about its base hinge (axis ∥ Z). `angle` in radians, 0 = closed.
    /// World transform of the half = vehicleWorld * restTransform * fairingOpen(side:angle:).
    static func fairingOpen(side: Float, angle: Float) -> float4x4 {
        float4x4(rotationAxis: Vec3(0, 0, 1), angle: -side * angle)
    }

    // MARK: booster

    static func booster(_ c: StackMeshConfig) -> [MeshPart] {
        let r = c.radius, top = c.boosterBodyHeight
        var skin = MeshData(), welds = MeshData(), dark = MeshData(), fittings = MeshData()
        // barrel + low forward dome (hidden inside the interstage)
        skin.append(MeshBuilder.lathe([SIMD2(0, top + 0.3), SIMD2(r * 0.6, top + 0.22), SIMD2(r - 0.05, top + 0.02), SIMD2(r, top),
                                       SIMD2(r, 0.0), SIMD2(r - 0.06, -0.04)], segments: 96))
        // circumferential welds + staggered vertical welds per ring
        weldRings(&welds, c, radius: r, from: 0, to: top)
        // thicker thrust-section doubler band near the base
        welds.append(MeshBuilder.lathe([SIMD2(r + 0.02, 2.6), SIMD2(r + 0.02, 2.2)], segments: 96))
        // heat shield with a skirt lip; engines (whose heads sit above it) poke through
        dark.append(MeshBuilder.lathe([SIMD2(r - 0.06, -0.04), SIMD2(r - 0.1, -0.06), SIMD2(0, -0.06)], segments: 96))
        // raceway on +Z with two pressurisation lines beside it
        let rw = c.racewayWidth, rd = c.racewayDepth
        fittings.append(MeshBuilder.box(size: Vec3(rw, top - 1.2, rd)), transform: float4x4(translation: Vec3(0, 0.8 + (top - 1.2) / 2, r + rd / 2)))
        for (k, x) in [Float(-0.36), 0.36].enumerated() {
            fittings.append(MeshBuilder.tube(points: [Vec3(x, 1.0, r + 0.07), Vec3(x, top * 0.5, r + 0.07), Vec3(x, top - 0.2, r + 0.07)],
                                             radius: 0.045 - Float(k) * 0.01, radialSegments: 10, samplesPerSpan: 4))
        }
        // raceway brackets every second ring
        var y: Float = 1.6
        while y < top - 1 {
            fittings.append(MeshBuilder.box(size: Vec3(rw + 0.16, 0.12, rd + 0.06)), transform: float4x4(translation: Vec3(0, y, r + rd / 2)))
            y += c.weldPitch * 2
        }
        return [
            MeshPart(name: "boosterSkin", data: skin, material: stainless),
            MeshPart(name: "boosterWelds", data: welds, material: weld),
            MeshPart(name: "boosterHeatShield", data: dark, material: heatShield),
            MeshPart(name: "boosterFittings", data: fittings, material: stainlessDark),
        ]
    }

    /// Raptor 3 parts from RaptorMesh, uniformly scaled to the configured nozzle exit and merged per material.
    static func scaledRaptor(_ s: Float) -> [MeshPart] {
        let t = float4x4(scaling: Vec3(repeating: s))
        return RaptorMesh.build().map { (p: MeshPart) -> MeshPart in
            var d = MeshData()
            d.append(p.data, transform: t)
            return MeshPart(name: "raptor_" + p.name, data: d, material: p.material, castsShadow: p.castsShadow, gimballed: p.gimballed)
        }
    }

    // MARK: interstage (local origin = interstage base on the axis)

    static func interstage(_ c: StackMeshConfig) -> [MeshPart] {
        let r = c.radius, h = c.interstageHeight
        var skin = MeshData(), welds = MeshData(), rcs = MeshData(), panels = MeshData(), ports = MeshData(), rims = MeshData()
        // outer shell (top → bottom) and inner wall (bottom → top, faces inward)
        skin.append(MeshBuilder.lathe([SIMD2(r - 0.05, h), SIMD2(r, h - 0.03), SIMD2(r, 0)], segments: 96))
        skin.append(MeshBuilder.lathe([SIMD2(r - 0.05, 0.1), SIMD2(r - 0.05, h)], segments: 96))
        weldRings(&welds, c, radius: r, from: 0, to: h)
        welds.append(MeshBuilder.torus(major: r - 0.02, minor: 0.04, majorSegments: 96, minorSegments: 6), transform: float4x4(translation: Vec3(0, h - 0.02, 0)))
        // raceway continues to the top lip
        rcs.append(MeshBuilder.box(size: Vec3(c.racewayWidth, h - 0.4, c.racewayDepth)),
                   transform: float4x4(translation: Vec3(0, (h - 0.4) / 2, r + c.racewayDepth / 2)))
        // four flush cold-gas RCS panels recessed into the skin (Ren 03:04: no protruding pods), four ports each
        for k in 0..<4 { rcsPanel(&panels, &ports, &rims, pod: k, y: c.boosterRCSHeight, radius: r) }
        // four stowed titanium grid fins above the RCS panels (sim: StackAssembly.gridFins, same azimuth and height):
        // a frame with a lattice of bars, folded flat against the skin until the booster deploys them after staging
        var fins = MeshData()
        let finY: Float = h - Float(StackAssembly.gridFinDrop)
        for k in 0..<4 {
            let a = Float(k) * .pi / 2 + Float(StackAssembly.gridFinPhase)
            let out = Vec3(sinf(a), 0, cosf(a))
            let rot = float4x4(rotationAxis: Vec3(0, 1, 0), angle: a)
            let ctr = out * (r + 0.09) + Vec3(0, finY, 0)
            for sx in [Float(-0.6), 0.6] {
                fins.append(MeshBuilder.box(size: Vec3(0.06, 1.4, 0.14)), transform: float4x4(translation: ctr) * rot * float4x4(translation: Vec3(sx, 0, 0)))
            }
            for sy in [Float(-0.7), 0.7] {
                fins.append(MeshBuilder.box(size: Vec3(1.26, 0.06, 0.14)), transform: float4x4(translation: ctr) * rot * float4x4(translation: Vec3(0, sy, 0)))
            }
            for g in 0..<6 {
                let t = -0.5 + Float(g) * 0.2
                fins.append(MeshBuilder.box(size: Vec3(0.025, 1.36, 0.12)), transform: float4x4(translation: ctr) * rot * float4x4(translation: Vec3(t, 0, 0)))
                fins.append(MeshBuilder.box(size: Vec3(1.16, 0.025, 0.12)),
                            transform: float4x4(translation: ctr) * rot * float4x4(translation: Vec3(0, t * 1.15, 0)))
            }
            // hinge block at the top edge, on the skin
            fins.append(MeshBuilder.box(size: Vec3(0.34, 0.12, 0.16)), transform: float4x4(translation: ctr + Vec3(0, 0.66, 0) - out * 0.02) * rot)
        }
        // the booster's RCS gas: its N₂ COPV strapped to the skin at +X (sim: StackAssembly.boosterCOPV, same spot)
        let copvB = copvParts(prefix: "booster", centre: StackAssembly.boosterCOPV, frameY: Float(StackAssembly.boosterTankTop), radius: r)
        return [
            MeshPart(name: "interstageSkin", data: skin, material: stainless),
            MeshPart(name: "interstageWelds", data: welds, material: weld),
            MeshPart(name: "boosterRCS", data: rcs, material: stainlessDark),
            MeshPart(name: "boosterRCSPanels", data: panels, material: rcsPanelSteel),
            MeshPart(name: "boosterRCSPorts", data: ports, material: portBlack),
            MeshPart(name: "boosterRCSRims", data: rims, material: .darkSteel),
            MeshPart(name: "gridFins", data: fins, material: Material(baseColor: Vec3(0.42, 0.41, 0.40), metallic: 1.0, roughness: 0.45, kind: .brushed)),
        ] + copvB
    }

    // MARK: second stage (local origin = S2 base on the axis)

    static func secondStage(_ c: StackMeshConfig) -> [MeshPart] {
        let r = c.radius, h = c.s2Height
        var skin = MeshData(), welds = MeshData(), fittings = MeshData(), dark = MeshData()
        var panels = MeshData(), ports = MeshData(), rims = MeshData()
        // flat forward bulkhead + barrel + open aft skirt
        skin.append(MeshBuilder.lathe([SIMD2(0, h), SIMD2(r - 0.04, h), SIMD2(r, h - 0.04), SIMD2(r, 0)], segments: 96))
        skin.append(MeshBuilder.lathe([SIMD2(r - 0.04, 0), SIMD2(r - 0.04, 1.9)], segments: 96))           // skirt inner wall
        // aft dome (visible from below, around the RVac)
        var dome: [SIMD2<Float>] = []
        for i in 0...8 {
            let t = Float(i) / 8
            dome.append(SIMD2((r - 0.04) * (1 - t) + 0.45 * t, 1.9 - 1.05 * sinf(t * .pi / 2)))
        }
        dome.append(SIMD2(0, 0.85))
        dark.append(MeshBuilder.lathe(dome, segments: 72))
        weldRings(&welds, c, radius: r, from: 0, to: h)
        welds.append(MeshBuilder.torus(major: r, minor: 0.035, majorSegments: 96, minorSegments: 6), transform: float4x4(translation: Vec3(0, 0.03, 0)))
        // raceway on +Z
        fittings.append(MeshBuilder.box(size: Vec3(c.racewayWidth, h - 1.0, c.racewayDepth)),
                        transform: float4x4(translation: Vec3(0, 0.5 + (h - 1.0) / 2, r + c.racewayDepth / 2)))
        for k in 0..<4 { rcsPanel(&panels, &ports, &rims, pod: k, y: c.s2RCSY, radius: r) }
        let copvU = copvParts(prefix: "s2", centre: StackAssembly.upperCOPV, frameY: 0, radius: r)
        return [
            MeshPart(name: "s2Skin", data: skin, material: stainless),
            MeshPart(name: "s2Welds", data: welds, material: weld),
            MeshPart(name: "s2Fittings", data: fittings, material: stainlessDark),
            MeshPart(name: "s2RCSPanels", data: panels, material: rcsPanelSteel),
            MeshPart(name: "s2RCSPorts", data: ports, material: portBlack),
            MeshPart(name: "s2RCSRims", data: rims, material: .darkSteel),
            MeshPart(name: "s2AftDome", data: dark, material: stainlessDark),
        ] + copvU
    }

    /// A stage's N₂ COPV (CraftMesh.copv, the builder RCS tank's mesh) at its sim position: `centre` in the segment
    /// frame, `frameY` = where this mesh's local origin sits in that frame; the capsule's straps face the hull.
    static func copvParts(prefix: String, centre: DVec3, frameY: Float, radius r: Float) -> [MeshPart] {
        let d = Float(StackAssembly.copvDiameter), l = Float(StackAssembly.copvLength)
        let ang: Float = atan2f(Float(centre.z), Float(centre.x))
        let out = Vec3(cosf(ang), 0, sinf(ang))
        let base: Vec3 = out * (r + d / 2 + 0.03) + Vec3(0, Float(centre.y) - frameY - l / 2, 0)
        let T: float4x4 = float4x4(translation: base) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: -ang)
        return CraftMesh.copv(radius: d / 2, length: l).map { p in
            var m = MeshData()
            m.append(p.data, transform: T)
            return MeshPart(name: prefix + p.name.prefix(1).uppercased() + p.name.dropFirst(), data: m, material: p.material)
        }
    }

    // MARK: RVac (local origin = gimbal-block top, hangs down −Y)

    static func rvac(_ c: StackMeshConfig) -> [MeshPart] {
        let H = c.rvacHeight, re = c.rvacExitDiameter / 2
        let bellTop: Float = -1.55, throatR: Float = 0.2
        var head = MeshData(), polished = MeshData(), coated = MeshData(), bell = MeshData(), liner = MeshData()
        polished.append(MeshBuilder.lathe([SIMD2(0, 0), SIMD2(0.14, 0), SIMD2(0.14, -0.25), SIMD2(0.24, -0.27)], segments: 48))
        head.append(MeshBuilder.lathe([SIMD2(0.24, -0.27), SIMD2(0.30, -0.30), SIMD2(0.30, -0.85), SIMD2(0.36, -0.9), SIMD2(0.36, -0.95)], segments: 64))
        coated.append(MeshBuilder.lathe([SIMD2(0.36, -0.95), SIMD2(0.52, -0.97), SIMD2(0.52, -1.05), SIMD2(0.28, -1.1),
                                         SIMD2(0.27, -1.4), SIMD2(throatR, bellTop)], segments: 64))
        coated.append(MeshBuilder.torus(major: 0.33, minor: 0.06, majorSegments: 64, minorSegments: 10), transform: float4x4(translation: Vec3(0, -1.75, 0)))
        coated.append(MeshBuilder.tube(points: [Vec3(0.3, -0.6, 0.1), Vec3(0.55, -0.9, 0.15), Vec3(0.45, -1.4, 0.2), Vec3(0.3, -1.72, 0.2)], radius: 0.07))
        coated.append(MeshBuilder.tube(points: [Vec3(-0.3, -0.6, -0.1), Vec3(-0.55, -0.95, -0.12), Vec3(-0.42, -1.45, -0.2), Vec3(-0.28, -1.72, -0.2)], radius: 0.06))
        var outer: [SIMD2<Float>] = [], inner: [SIMD2<Float>] = []
        let n = 36
        for i in 0...n {
            let t = Float(i) / Float(n)
            outer.append(SIMD2(rvacBellRadius(t, throat: throatR, exit: re), bellTop - t * (H + bellTop)))
        }
        outer.append(SIMD2(re - 0.02, -H))
        for i in stride(from: n, through: 0, by: -1) {
            let t = Float(i) / Float(n)
            inner.append(SIMD2(rvacBellRadius(t, throat: throatR, exit: re) - 0.02, bellTop - t * (H + bellTop)))
        }
        inner.append(SIMD2(0, bellTop + 0.25))
        // radiatively cooled extension: hottest near the throat end, still orange-hot at the lip (uv.z → wall glow)
        let heatFn: (Float) -> Float = { y in 0.6 + 0.4 * clampf((y + H) / max(H + bellTop, 0.1), 0, 1) }
        bell.append(MeshBuilder.lathe(outer, segments: 96, creaseDegrees: 40, heat: heatFn, detail: 2))
        liner.append(MeshBuilder.lathe(inner, segments: 96, creaseDegrees: 40, heat: heatFn,
                                       aoFn: { _, y in 0.35 + 0.65 * clampf((-1.6 - y) / 2.4, 0, 1) }))
        // stiffener rings on the bell extension
        for t in [Float(0.35), 0.7] {
            let yy = bellTop - t * (H + bellTop)
            coated.append(MeshBuilder.torus(major: rvacBellRadius(t, throat: throatR, exit: re) + 0.01, minor: 0.03, majorSegments: 96, minorSegments: 6),
                          transform: float4x4(translation: Vec3(0, yy, 0)))
        }
        return [
            MeshPart(name: "rvacHead", data: head, material: .darkSteel),
            MeshPart(name: "rvacGimbal", data: polished, material: .polishedSteel),
            MeshPart(name: "rvacCoated", data: coated, material: .coatedBlack),
            MeshPart(name: "rvacBell", data: bell, material: .nozzleBlack),
            MeshPart(name: "rvacLiner", data: liner, material: Material(baseColor: Vec3(0.20, 0.17, 0.15), metallic: 1.0, roughness: 0.55, kind: .nozzleInterior)),
        ]
    }

    /// RVac bell radius along the bell, t = 0 at the throat end → 1 at the exit.
    static func rvacBellRadius(_ t: Float, throat: Float, exit: Float) -> Float {
        throat + (exit - throat) * (1 - powf(1 - t, 1.7))
    }

    // MARK: fairing

    /// Outer-mould profile of the fairing (r, y), tip → base, y measured from the fairing base.
    static func fairingProfile(_ c: StackMeshConfig) -> [SIMD2<Float>] {
        let R = c.radius, L = c.fairingHeight - c.fairingCylinderHeight, y0 = c.fairingCylinderHeight
        let rho = (R * R + L * L) / (2 * R)
        let ogive: (Float) -> Float = { x in sqrtf(max(rho * rho - x * x, 0)) + R - rho }
        // blunt cap: ogive stops where r = nose radius, finished with a quarter-ellipse
        var xCut = L
        let steps = 400
        for i in 0...steps {
            let x = L * Float(i) / Float(steps)
            if ogive(x) <= c.fairingNoseRadius { xCut = x; break }
        }
        let capH = c.fairingHeight - (y0 + xCut)
        var prof: [SIMD2<Float>] = []
        for i in 0...4 {
            let a = Float(i) / 4 * (.pi / 2)
            prof.append(SIMD2(c.fairingNoseRadius * sinf(a), y0 + xCut + capH * cosf(a)))
        }
        let nO = 28
        for i in 1...nO {
            let x = xCut * (1 - Float(i) / Float(nO))
            prof.append(SIMD2(ogive(x), y0 + x))
        }
        prof.append(SIMD2(R, 0))
        return prof
    }

    /// One clamshell half, local origin = its hinge (outer skin at the base, on the X axis). side +1 = A (+X), −1 = B.
    static func fairingHalf(_ c: StackMeshConfig, side: Float) -> [MeshPart] {
        let R = c.radius
        let prof = fairingProfile(c)
        let a0: Float = side > 0 ? 0 : .pi
        let a1 = a0 + .pi
        let g = c.fairingSeamGap
        var skin = MeshData(), welds = MeshData()
        let inner: [SIMD2<Float>] = prof.reversed().map { (p: SIMD2<Float>) -> SIMD2<Float> in SIMD2<Float>(max(p.x - c.fairingThickness, 0), p.y) }
        skin.append(latheArc(prof, from: a0 + g, to: a1 - g, segments: 64))
        skin.append(latheArc(inner, from: a0 + g, to: a1 - g, segments: 64))
        // seam edges: close the shell thickness, plus a raised seam rail along each split line
        for (a, sgn) in [(a0 + g, Float(-1)), (a1 - g, Float(1))] {
            skin.append(edgeWall(outer: prof, inner: Array(inner.reversed()), angle: a, facingSign: sgn))
            let band: Float = 0.035 / R
            let ba = sgn < 0 ? a : a - band
            welds.append(latheArc(prof.map { SIMD2($0.x + 0.012, $0.y) }, from: ba, to: ba + band, segments: 1))
        }
        // circumferential welds on the barrel and up the ogive, base flange
        var y = c.weldPitch
        while y < c.fairingHeight - 1.5 {
            let rr = profileRadius(prof, at: y) + 0.008
            welds.append(latheArc([SIMD2(rr, y + 0.02), SIMD2(rr, y - 0.02)], from: a0 + g, to: a1 - g, segments: 48))
            y += c.weldPitch
        }
        welds.append(latheArc([SIMD2(R + 0.03, 0.16), SIMD2(R + 0.03, 0.0), SIMD2(R - 0.06, 0.0)], from: a0 + g, to: a1 - g, segments: 48))
        // move so the hinge (side·R, 0, 0) is the origin
        let toHinge = float4x4(translation: Vec3(-side * R, 0, 0))
        var s2 = MeshData(), w2 = MeshData()
        s2.append(skin, transform: toHinge)
        w2.append(welds, transform: toHinge)
        let tag = side > 0 ? "A" : "B"
        return [
            MeshPart(name: "fairing\(tag)Skin", data: s2, material: stainless),
            MeshPart(name: "fairing\(tag)Welds", data: w2, material: weld),
        ]
    }

    static func profileRadius(_ prof: [SIMD2<Float>], at y: Float) -> Float {
        for i in 0..<(prof.count - 1) {
            let a = prof[i], b = prof[i + 1]
            if (a.y - y) * (b.y - y) <= 0, abs(a.y - b.y) > 1e-6 {
                return a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)
            }
        }
        return prof.last?.x ?? 0
    }

    // MARK: payload

    static func payloadAdapter(_ c: StackMeshConfig) -> [MeshPart] {
        let h = c.adapterHeight
        var m = MeshData(), ring = MeshData()
        m.append(MeshBuilder.lathe([SIMD2(0, h), SIMD2(c.adapterTopRadius, h), SIMD2(c.adapterTopRadius, h - 0.06),
                                    SIMD2(c.adapterTopRadius * 1.3, h - 0.5), SIMD2(c.adapterBaseRadius, 0.12),
                                    SIMD2(c.adapterBaseRadius + 0.08, 0.12), SIMD2(c.adapterBaseRadius + 0.08, 0)], segments: 64))
        ring.append(MeshBuilder.torus(major: c.adapterTopRadius, minor: 0.012, majorSegments: 40, minorSegments: 6),
                    transform: float4x4(translation: Vec3(0, h - 0.03, 0)))
        return [
            MeshPart(name: "payloadAdapter", data: m, material: Material(baseColor: Vec3(0.55, 0.56, 0.58), metallic: 0.9, roughness: 0.4, kind: .brushed)),
            MeshPart(name: "payloadClamp", data: ring, material: .boltSteel),
        ]
    }

    /// A real-size banana lying on its side, curving up at both ends. Local origin = mid-point of its centreline.
    static func banana(_ c: StackMeshConfig) -> [MeshPart] {
        let L = c.bananaLength, sag = c.bananaCurve, rMax = c.bananaRadius
        let n = 28
        var pts: [Vec3] = [], radii: [Float] = []
        for i in 0...n {
            let t = Float(i) / Float(n)
            let u = t - 0.5
            pts.append(Vec3(u * L, 4 * sag * u * u, 0))
            radii.append(max(rMax * powf(sinf(.pi * (0.04 + 0.92 * t)), 0.55), 0.003))
        }
        var peel = MeshData(), brown = MeshData()
        peel.append(sweep(pts, radii: radii, sides: 10, ridges: 5, ridgeDepth: 0.07))
        // stem at the +X end (continues along the tangent), dark blossom nub at the −X end
        let tEnd = simd_normalize(pts[n] - pts[n - 1])
        brown.append(sweep([pts[n] - tEnd * 0.004, pts[n] + tEnd * 0.012, pts[n] + tEnd * 0.026 + Vec3(0, -0.002, 0)],
                           radii: [0.0045, 0.0042, 0.0048], sides: 8, ridges: 0, ridgeDepth: 0))
        let tStart = simd_normalize(pts[0] - pts[1])
        brown.append(sweep([pts[0] - tStart * 0.002, pts[0] + tStart * 0.005], radii: [0.0038, 0.0025], sides: 8, ridges: 0, ridgeDepth: 0))
        return [
            MeshPart(name: "bananaPeel", data: peel, material: bananaYellow),
            MeshPart(name: "bananaStem", data: brown, material: bananaBrown),
        ]
    }

    // MARK: helpers

    /// Circumferential weld beads every weldPitch between `from` and `to`, plus one short staggered vertical weld per ring.
    static func weldRings(_ m: inout MeshData, _ c: StackMeshConfig, radius r: Float, from y0: Float, to y1: Float) {
        var y = y0 + c.weldPitch
        var k = 0
        while y < y1 - 0.1 {
            m.append(MeshBuilder.torus(major: r + 0.004, minor: c.weldBead, majorSegments: 96, minorSegments: 4),
                     transform: float4x4(translation: Vec3(0, y, 0)))
            let a = Float(k) * 2.4 + 0.7
            let p0 = Vec3(sinf(a) * (r + 0.004), y - c.weldPitch, cosf(a) * (r + 0.004))
            let p1 = Vec3(p0.x, y, p0.z)
            m.append(MeshBuilder.beam(from: p0, to: p1, width: c.weldBead * 1.6))
            y += c.weldPitch
            k += 1
        }
    }

    /// Flush RCS panel for sim pod `k` (StackAssembly.rcsPodAngle) at height y: a slightly darker inset plate in the skin
    /// outlined by a dark recess groove, with four nozzle ports (dark bore + thin steel lip + a scarf groove showing which
    /// way the gas leaves). Port centres come from StackAssembly.rcsPort, so the puffs leave exactly from them.
    /// Lathe convention: mesh angle am = π/2 − sim angle (x = r·sin am, z = r·cos am  ==  (cos a, 0, sin a)).
    static func rcsPanel(_ panel: inout MeshData, _ dark: inout MeshData, _ rims: inout MeshData, pod k: Int, y: Float, radius r: Float) {
        let am = Float.pi / 2 - Float(StackAssembly.rcsPodAngle(k))
        let hw = Float(StackAssembly.rcsPanelHalfWidth), hh = Float(StackAssembly.rcsPanelHalfHeight)
        let dth = hw / r, g: Float = 0.016               // groove half-width (m)
        panel.append(latheArc([SIMD2(r + 0.003, y + hh), SIMD2(r + 0.003, y - hh)], from: am - dth, to: am + dth, segments: 8))
        // recess groove: top / bottom bands and the two side bands, a hair proud of the plate
        let rg = r + 0.005
        dark.append(latheArc([SIMD2(rg, y + hh + g), SIMD2(rg, y + hh - g)], from: am - dth - g / r, to: am + dth + g / r, segments: 8))
        dark.append(latheArc([SIMD2(rg, y - hh + g), SIMD2(rg, y - hh - g)], from: am - dth - g / r, to: am + dth + g / r, segments: 8))
        for s in [Float(-1), 1] {
            dark.append(latheArc([SIMD2(rg, y + hh), SIMD2(rg, y - hh)], from: am + s * dth - g / r, to: am + s * dth + g / r, segments: 1))
        }
        func yTo(_ d: Vec3) -> float4x4 {
            let up = Vec3(0, 1, 0)
            let ax = simd_cross(up, d), sn = simd_length(ax)
            if sn > 1e-5 { return float4x4(rotationAxis: ax / sn, angle: atan2f(sn, simd_dot(up, d))) }
            return simd_dot(up, d) < 0 ? float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi) : matrix_identity_float4x4
        }
        for j in 0..<4 {
            let port = StackAssembly.rcsPort(pod: k, port: j, y: Double(y), radius: Double(r))
            let p = port.position.float, ex = port.exhaust.float
            let out = simd_normalize(Vec3(p.x, 0, p.z))
            let face = yTo(out)
            dark.append(MeshBuilder.cylinder(radius: 0.052, height: 0.012, segments: 14), transform: float4x4(translation: p + out * 0.004) * face)
            rims.append(MeshBuilder.torus(major: 0.06, minor: 0.009, majorSegments: 16, minorSegments: 5),
                        transform: float4x4(translation: p + out * 0.006) * face)
            // scarf groove: the skin is cut away downstream of the port along the exhaust direction
            let along = simd_normalize(ex - out * simd_dot(ex, out))
            dark.append(MeshBuilder.beam(from: p + out * 0.005, to: p + along * 0.11 + out * 0.005, width: 0.034))
        }
    }

    /// RCS pod on the skin at `angle` (lathe convention: x = r·sin, z = r·cos), with three thruster bells.
    static func rcsPod(_ body: inout MeshData, _ nozzles: inout MeshData, angle a: Float, y: Float, radius r: Float, size: Vec3) {
        let out = Vec3(sinf(a), 0, cosf(a))
        let side = Vec3(cosf(a), 0, -sinf(a))
        let rot = float4x4(rotationAxis: Vec3(0, 1, 0), angle: a)       // box local +Z → `out`
        let centre = out * (r + size.z / 2 - 0.02) + Vec3(0, y, 0)
        body.append(MeshBuilder.box(size: size), transform: float4x4(translation: centre) * rot)
        let toSide = float4x4(rotationAxis: Vec3(0, 0, 1), angle: .pi / 2)    // cylinder axis Y → X (local)
        let toOut = float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2)     // cylinder axis Y → Z (local)
        for s in [Float(-1), 1] {
            let p = centre + side * s * (size.x / 2 + 0.04)
            nozzles.append(MeshBuilder.cylinder(radius: 0.07, height: 0.1, segments: 12), transform: float4x4(translation: p) * rot * toSide)
        }
        nozzles.append(MeshBuilder.cylinder(radius: 0.07, height: 0.1, segments: 12),
                       transform: float4x4(translation: centre + out * (size.z / 2 + 0.04)) * rot * toOut)
    }

    /// `MeshBuilder.lathe` restricted to the angular range a0...a1 (same parameterisation and winding).
    static func latheArc(_ profile: [SIMD2<Float>], from a0: Float, to a1: Float, segments: Int, creaseDegrees: Float = 32) -> MeshData {
        var m = MeshData()
        guard profile.count >= 2, segments >= 1 else { return m }
        let n = profile.count
        var segN: [SIMD2<Float>] = []
        var segLen: [Float] = []
        for i in 0..<(n - 1) {
            let d = profile[i + 1] - profile[i]
            let l = max(simd_length(d), 1e-6)
            segLen.append(l)
            segN.append(SIMD2<Float>(-d.y, d.x) / l)
        }
        let cosCrease = cosf(creaseDegrees * .pi / 180)
        var vAcc: Float = 0
        for s in 0..<(n - 1) {
            let a = profile[s], b = profile[s + 1]
            var na = segN[s], nb = segN[s]
            if s > 0, simd_dot(segN[s - 1], segN[s]) > cosCrease { na = simd_normalize(segN[s - 1] + segN[s]) }
            if s < n - 2, simd_dot(segN[s + 1], segN[s]) > cosCrease { nb = simd_normalize(segN[s + 1] + segN[s]) }
            let base = UInt32(m.vertices.count)
            let v0 = vAcc, v1 = vAcc + segLen[s]
            vAcc = v1
            for k in 0...segments {
                let ang = a0 + (a1 - a0) * Float(k) / Float(segments)
                let c = cosf(ang), sn = sinf(ang)
                for (p, nn, vv) in [(a, na, v0), (b, nb, v1)] {
                    m.vertices.append(Vertex(position: Vec4(p.x * sn, p.y, p.x * c, 1), normal: Vec4(nn.x * sn, nn.y, nn.x * c, 0),
                                             uv: Vec4(ang * max(p.x, 0.001), vv, 0, 0)))
                }
            }
            for k in 0..<segments {
                let i0 = base + UInt32(k * 2)
                m.indices += [i0, i0 + 1, i0 + 2, i0 + 2, i0 + 1, i0 + 3]
            }
        }
        return m
    }

    /// Flat strip closing a shell between matching outer and inner profiles at one angle.
    /// facingSign −1 faces toward decreasing angle, +1 toward increasing angle.
    static func edgeWall(outer: [SIMD2<Float>], inner: [SIMD2<Float>], angle a: Float, facingSign: Float) -> MeshData {
        var m = MeshData()
        let dir = Vec3(sinf(a), 0, cosf(a))
        let nrm = Vec3(cosf(a), 0, -sinf(a)) * facingSign
        let count = min(outer.count, inner.count)
        for i in 0..<(count - 1) {
            let src: [SIMD2<Float>] = [outer[i], outer[i + 1], inner[i], inner[i + 1]]
            let q: [Vec3] = src.map { (p: SIMD2<Float>) -> Vec3 in dir * p.x + Vec3(0, p.y, 0) }
            let base = UInt32(m.vertices.count)
            for p in q { m.vertices.append(Vertex(position: Vec4(p, 1), normal: Vec4(nrm, 0), uv: Vec4(p.y, 0, 0, 0))) }
            let geo = simd_cross(q[1] - q[0], q[2] - q[0])
            m.indices += simd_dot(geo, nrm) > 0 ? [base, base + 1, base + 2, base + 2, base + 1, base + 3]
                                                : [base, base + 2, base + 1, base + 1, base + 2, base + 3]
        }
        return m
    }

    /// Tube with a per-point radius along a polyline lying in the XY plane (banana, stems).
    /// `ridges` > 0 gives the cross-section that many soft flat-ish faces.
    static func sweep(_ pts: [Vec3], radii: [Float], sides: Int, ridges: Int, ridgeDepth: Float) -> MeshData {
        var m = MeshData()
        guard pts.count >= 2, radii.count == pts.count else { return m }
        let bz = Vec3(0, 0, 1)
        var along: Float = 0
        for i in 0..<pts.count {
            let a = pts[max(i - 1, 0)], b = pts[min(i + 1, pts.count - 1)]
            let t = simd_normalize(b - a)
            let nrm = simd_normalize(simd_cross(bz, t))
            let bin = simd_cross(t, nrm)
            if i > 0 { along += simd_length(pts[i] - pts[i - 1]) }
            for j in 0...sides {
                let th = Float(j) / Float(sides) * 2 * .pi
                let rr = radii[i] * (1 + ridgeDepth * cosf(Float(ridges) * th))
                let dirv = nrm * cosf(th) + bin * sinf(th)
                m.vertices.append(Vertex(position: Vec4(pts[i] + dirv * rr, 1), normal: Vec4(dirv, 0), uv: Vec4(th * radii[i], along, 0, 0)))
            }
        }
        let stride = UInt32(sides + 1)
        for i in 0..<UInt32(pts.count - 1) {
            for j in 0..<UInt32(sides) {
                let a = i * stride + j, b = (i + 1) * stride + j
                m.indices += [a, a + 1, b, b, a + 1, b + 1]
            }
        }
        return m
    }
}
