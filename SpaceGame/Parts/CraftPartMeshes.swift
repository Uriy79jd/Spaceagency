// CraftPartMeshes.swift — meshes for the parts-library round: grid fins, landing legs, catch pins, solar arrays,
// windows, satellite buses and antenna dishes (crew cabins and tank cut-aways: CraftCabinMesh.swift). Frames as in
// CraftPartLibrary.swift; moving pieces carry the names CraftArticulation animates.

import simd
import Foundation

extension CraftMesh {
    static let titanium = Material(baseColor: Vec3(0.46, 0.45, 0.43), metallic: 1.0, roughness: 0.48, kind: .brushed)
    static let legCarbon = Material(baseColor: Vec3(0.055, 0.055, 0.06), metallic: 0.15, roughness: 0.4, kind: .standard)
    static let aluminium = Material(baseColor: Vec3(0.80, 0.80, 0.80), metallic: 1.0, roughness: 0.3, kind: .brushed)
    static let solarCells = Material(baseColor: Vec3(0.025, 0.04, 0.12), metallic: 0.55, roughness: 0.16, kind: .standard)
    static let panelBack = Material(baseColor: Vec3(0.82, 0.82, 0.80), metallic: 0.0, roughness: 0.6, kind: .paint)
    static let mli = Material(baseColor: Vec3(0.86, 0.62, 0.20), metallic: 1.0, roughness: 0.38, kind: .brushed)
    static let mliSilver = Material(baseColor: Vec3(0.88, 0.88, 0.90), metallic: 1.0, roughness: 0.3, kind: .brushed)
    static let windowGlass = Material(baseColor: Vec3(0.015, 0.02, 0.026), metallic: 0.0, roughness: 0.04, kind: .standard)
    static let rubberPad = Material(baseColor: Vec3(0.09, 0.09, 0.09), metallic: 0.0, roughness: 0.85, kind: .standard)

    /// A box from a to b (any direction), cross-section w (across, in the plane ⊥ `side`) × t.
    static func plate(_ a: Vec3, _ b: Vec3, width w: Float, thickness t: Float, up: Vec3 = Vec3(0, 1, 0)) -> MeshData {
        let d = b - a
        let len = simd_length(d)
        guard len > 1e-5 else { return MeshData() }
        let x = d / len
        var y = up - x * simd_dot(up, x)
        if simd_length(y) < 1e-4 { y = Vec3(0, 0, 1) - x * x.z }
        y = simd_normalize(y)
        let z = simd_cross(x, y)
        let m = float4x4(columns: (Vec4(x, 0), Vec4(y, 0), Vec4(z, 0), Vec4((a + b) * 0.5, 1)))
        var out = MeshData()
        out.append(MeshBuilder.box(size: Vec3(len, w, t)), transform: m)
        return out
    }

    /// Cylinder along +X from x0 to x1 (MeshBuilder's cylinders stand on Y).
    static func xCylinder(radius: Float, from x0: Float, to x1: Float, y: Float = 0, z: Float = 0, segments: Int = 16) -> MeshData {
        var m = MeshData()
        m.append(MeshBuilder.cylinder(radius: radius, height: x1 - x0, segments: segments),
                 transform: float4x4(translation: Vec3((x0 + x1) / 2, y, z)) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: -.pi / 2))
        return m
    }

    // MARK: grid fin

    /// Welded titanium grid fin, deployed: lattice out along +X (span = height), width along Z (= diameter), chord
    /// along Y. The hinge fitting and actuator stay on the hull; "fin*" pieces fold (CraftArticulation).
    static func gridFin(_ p: CraftPart) -> [MeshPart] {
        let S = Float(max(p.height, 0.4)), W = Float(max(p.diameter, 0.4))
        let chord: Float = min(0.42, 0.12 + 0.16 * S)
        let x0: Float = 0.16, x1 = x0 + S
        var frame = MeshData(), lattice = MeshData(), root = MeshData(), mount = MeshData()
        let ft: Float = 0.05                                          // frame bar thickness
        // outer frame: two long sides (along X) and two ends (along Z)
        for z in [-W / 2, W / 2] { frame.append(plate(Vec3(x0, 0, z), Vec3(x1, 0, z), width: chord, thickness: ft)) }
        for x in [x0, x1] { frame.append(plate(Vec3(x, 0, -W / 2 - ft / 2), Vec3(x, 0, W / 2 + ft / 2), width: chord, thickness: ft)) }
        // diamond lattice: webs at ±45° every ~0.15 m, clipped to the frame
        let pitch: Float = max(0.11, min(0.17, min(S, W) / 8))
        let step = pitch * sqrtf(2)
        var c = x0 - W / 2 + step / 2
        while c < x1 + W / 2 {
            // x − z = c
            let lo1 = max(x0 - c, -W / 2), hi1 = min(x1 - c, W / 2)
            if hi1 - lo1 > 0.03 { lattice.append(plate(Vec3(lo1 + c, 0, lo1), Vec3(hi1 + c, 0, hi1), width: chord, thickness: 0.012)) }
            c += step
        }
        c = x0 - W / 2 + step / 2
        while c < x1 + W / 2 {
            // x + z = c
            let lo2 = max(c - x1, -W / 2), hi2 = min(c - x0, W / 2)
            if hi2 - lo2 > 0.03 { lattice.append(plate(Vec3(c - lo2, 0, lo2), Vec3(c - hi2, 0, hi2), width: chord, thickness: 0.012)) }
            c += step
        }
        // root: torque tube from the hinge into the frame, clevis lugs, leading-edge fairing at the base
        root.append(xCylinder(radius: 0.07, from: 0, to: x0 + 0.02))
        root.append(MeshBuilder.box(size: Vec3(0.12, chord * 0.9, W * 0.5)), transform: float4x4(translation: Vec3(x0 - 0.02, 0, 0)))
        for z in [Float(-0.09), 0.09] {
            root.append(MeshBuilder.box(size: Vec3(0.12, 0.14, 0.03)), transform: float4x4(translation: Vec3(0.04, 0, z)))
        }
        // hull side: actuator housing with bolt flange, electrohydraulic unit and lines (does not move)
        mount.append(MeshBuilder.box(size: Vec3(0.08, 0.5, 0.5)), transform: float4x4(translation: Vec3(0.04, 0, 0)))
        mount.append(MeshBuilder.cylinder(radius: 0.11, height: 0.3, segments: 18), transform: float4x4(translation: Vec3(0.05, 0.26, 0)))
        for (yy, zz) in [(Float(-0.2), Float(-0.2)), (-0.2, 0.2), (0.2, -0.2), (0.2, 0.2)] {
            mount.append(xCylinder(radius: 0.018, from: 0.08, to: 0.105, y: yy, z: zz, segments: 8))
        }
        mount.append(MeshBuilder.tube(points: [Vec3(0.06, 0.4, 0.05), Vec3(0.05, 0.9, 0.07), Vec3(0.03, 1.4, 0.07)], radius: 0.016,
                                      radialSegments: 8, samplesPerSpan: 5))
        return [
            MeshPart(name: "finFrame", data: frame, material: titanium),
            MeshPart(name: "finLattice", data: lattice, material: titanium),
            MeshPart(name: "finRoot", data: root, material: darkSteel),
            MeshPart(name: "mount", data: mount, material: darkSteel),
        ]
    }

    // MARK: landing leg

    /// Carbon-fibre landing leg, stowed: up along the hull from the hinge at the origin; deploys out and down
    /// (CraftArticulation.legSwing) with a telescoping strut from a hull anchor near the hinge to the knee.
    static func landingLeg(_ p: CraftPart) -> [MeshPart] {
        let h = Float(max(p.height, 2)), w = Float(max(p.diameter, 0.3))
        var leg = MeshData(), legDark = MeshData(), pad = MeshData(), hinge = MeshData()
        var sOut = MeshData(), sIn = MeshData()
        // main beam: tapered (wide at the hinge), from x 0.18 to 0.5, built in short stations so the taper reads
        let n = 6
        for i in 0..<n {
            let t0 = Float(i) / Float(n), t1 = Float(i + 1) / Float(n)
            let y0 = 0.25 + (h - 0.6) * t0, y1 = 0.25 + (h - 0.6) * t1
            let wd = w * (1.0 - 0.35 * (t0 + t1) / 2)
            let th = 0.32 * (1.0 - 0.3 * (t0 + t1) / 2)
            leg.append(MeshBuilder.box(size: Vec3(th, y1 - y0 + 0.005, wd)), transform: float4x4(translation: Vec3(0.18 + th / 2, (y0 + y1) / 2, 0)))
        }
        // outer aero fairing ridge + edge doublers
        leg.append(plate(Vec3(0.5, 0.3, 0), Vec3(0.43, h - 0.4, 0), width: 0.1, thickness: w * 0.45, up: Vec3(1, 0, 0)))
        for z in [-w * 0.5, w * 0.5] {
            legDark.append(plate(Vec3(0.2, 0.3, z * 0.98), Vec3(0.2, h - 0.5, z * 0.66), width: 0.05, thickness: 0.03, up: Vec3(1, 0, 0)))
        }
        // knee bracket (strut joint) on the inner face
        let kneeRest = CraftArticulation.legKneeRest(h)
        legDark.append(MeshBuilder.box(size: Vec3(0.12, 0.3, 0.22)), transform: float4x4(translation: Vec3(0.15, kneeRest.y, 0)))
        legDark.append(MeshBuilder.cylinder(radius: 0.06, height: 0.26, segments: 12),
                       transform: float4x4(translation: kneeRest) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
        // hinge clevis at the root (moves with the leg) + crush-core foot at the tip, pad levelled for the deployed pose
        legDark.append(MeshBuilder.cylinder(radius: 0.1, height: w * 0.9, segments: 16),
                       transform: float4x4(translation: Vec3(0.25, 0.12, 0)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
        let sw = CraftArticulation.legSwing
        let padN = Vec3(sinf(sw), -cosf(sw), 0)                       // −Y after the swing
        let padC = Vec3(0.34, h - 0.15, 0) + padN * 0.12
        let up = Vec3(0, 1, 0)
        let ax = simd_normalize(simd_cross(up, padN))
        let rot = float4x4(rotationAxis: ax, angle: acosf(simd_dot(up, padN)))
        pad.append(MeshBuilder.cylinder(radius: w * 0.62, height: 0.09, segments: 24), transform: float4x4(translation: padC) * rot)
        pad.append(MeshBuilder.cylinder(radius: w * 0.3, height: 0.32, segments: 16),
                   transform: float4x4(translation: padC - padN * 0.18) * rot)
        // hull side: hinge fittings and the strut's anchor (fixed)
        for z in [-w * 0.5, w * 0.5] {
            hinge.append(MeshBuilder.box(size: Vec3(0.3, 0.42, 0.07)), transform: float4x4(translation: Vec3(0.15, 0.12, z)))
        }
        let anchor = CraftArticulation.legAnchor(h)
        hinge.append(MeshBuilder.box(size: Vec3(0.1, 0.34, 0.3)), transform: float4x4(translation: Vec3(0.05, anchor.y, 0)))
        // telescoping strut: outer tube from the anchor, inner (chromed) rod from the knee, each 80 % of the rest span
        let L = simd_length(kneeRest - anchor)
        let dirUp = simd_normalize(kneeRest - anchor)
        sOut.append(MeshBuilder.tube(points: [anchor, anchor + dirUp * (L * 0.8)], radius: 0.075, radialSegments: 14, samplesPerSpan: 1))
        sIn.append(MeshBuilder.tube(points: [kneeRest, kneeRest - dirUp * (L * 0.8)], radius: 0.05, radialSegments: 12, samplesPerSpan: 1))
        return [
            MeshPart(name: "legBeam", data: leg, material: legCarbon),
            MeshPart(name: "legFittings", data: legDark, material: darkSteel),
            MeshPart(name: "legPad", data: pad, material: rubberPad),
            MeshPart(name: "hinge", data: hinge, material: darkSteel),
            MeshPart(name: "strutOuter", data: sOut, material: legCarbon),
            MeshPart(name: "strutInRod", data: sIn, material: Material.polishedSteel),
        ]
    }

    // MARK: catch pin

    /// Forged catch hardpoint: doubler plate on the skin, a load box and a stubby pin out along +X with a roller
    /// sleeve and end cap (what the tower's arms take the booster's weight on).
    static func catchPin(_ p: CraftPart) -> [MeshPart] {
        let r = Float(max(p.radius, 0.15))
        var base = MeshData(), pin = MeshData(), roller = MeshData()
        base.append(MeshBuilder.box(size: Vec3(0.05, 0.75, 0.7)), transform: float4x4(translation: Vec3(0.025, 0, 0)))
        base.append(plate(Vec3(0.05, 0, 0), Vec3(0.32, 0, 0), width: 0.55, thickness: 0.5))
        for (yy, zz) in [(Float(-0.3), Float(-0.28)), (-0.3, 0.28), (0.3, -0.28), (0.3, 0.28), (0, -0.3), (0, 0.3)] {
            base.append(xCylinder(radius: 0.022, from: 0.05, to: 0.08, y: yy, z: zz, segments: 8))
        }
        // gussets
        for z in [Float(-0.2), 0.2] {
            base.append(plate(Vec3(0.06, -0.33, z), Vec3(0.3, -0.26, z), width: 0.16, thickness: 0.04, up: Vec3(0, 1, 0)))
        }
        pin.append(xCylinder(radius: r * 0.42, from: 0.3, to: 0.9, segments: 24))
        pin.append(xCylinder(radius: r * 0.5, from: 0.86, to: 0.92, segments: 24))
        roller.append(xCylinder(radius: r * 0.47, from: 0.42, to: 0.8, segments: 24))
        return [
            MeshPart(name: "pinBase", data: base, material: darkSteel),
            MeshPart(name: "pin", data: pin, material: Material.polishedSteel),
            MeshPart(name: "pinRoller", data: roller, material: Material.blackPlastic),
        ]
    }

    // MARK: solar array

    /// Folding solar wing: a drive on the skin, a yoke boom out to the first hinge, then panels hinged edge to edge
    /// (accordion fold, CraftArticulation). Cells on the panels' +Z face, white substrate behind.
    static func solarArray(_ p: CraftPart) -> [MeshPart] {
        let W = Float(max(p.diameter, 0.4))
        let pl = CraftArticulation.panelLength(p)
        let n = CraftArticulation.panelCount(p)
        var parts: [MeshPart] = []
        var drive = MeshData(), boom = MeshData()
        drive.append(xCylinder(radius: 0.16, from: 0, to: 0.16, segments: 20))
        drive.append(MeshBuilder.box(size: Vec3(0.06, 0.5, 0.36)), transform: float4x4(translation: Vec3(0.03, 0, 0)))
        boom.append(xCylinder(radius: 0.045, from: 0.14, to: CraftArticulation.arrayRoot, segments: 12))
        boom.append(plate(Vec3(CraftArticulation.arrayRoot - 0.05, -W * 0.42, 0), Vec3(CraftArticulation.arrayRoot - 0.05, W * 0.42, 0),
                          width: 0.06, thickness: 0.04, up: Vec3(1, 0, 0)))
        boom.append(plate(Vec3(0.16, 0, 0), Vec3(CraftArticulation.arrayRoot - 0.05, -W * 0.4, 0), width: 0.03, thickness: 0.03, up: Vec3(0, 0, 1)))
        boom.append(plate(Vec3(0.16, 0, 0), Vec3(CraftArticulation.arrayRoot - 0.05, W * 0.4, 0), width: 0.03, thickness: 0.03, up: Vec3(0, 0, 1)))
        parts.append(MeshPart(name: "drive", data: drive, material: darkSteel))
        parts.append(MeshPart(name: "boomYoke", data: boom, material: aluminium))
        // one panel, centred on its own origin (length along X, width along Y, cells facing +Z)
        let nx = max(2, Int((pl / 0.36).rounded())), ny = max(2, Int((W / 0.36).rounded()))
        let gap: Float = 0.022
        let cw = (pl - 0.06) / Float(nx), ch = (W - 0.06) / Float(ny)
        var cells = MeshData(), back = MeshData()
        back.append(MeshBuilder.box(size: Vec3(pl - 0.02, W, 0.022)))
        for i in 0..<nx {
            for j in 0..<ny {
                let cx = -pl / 2 + 0.03 + cw * (Float(i) + 0.5)
                let cy = -W / 2 + 0.03 + ch * (Float(j) + 0.5)
                cells.append(MeshBuilder.box(size: Vec3(cw - gap, ch - gap, 0.006)), transform: float4x4(translation: Vec3(cx, cy, 0.013)))
            }
        }
        // hinge knuckles at both short ends
        for x in [-pl / 2 + 0.01, pl / 2 - 0.01] {
            for y in [-W * 0.35, W * 0.35] {
                back.append(MeshBuilder.cylinder(radius: 0.018, height: 0.12, segments: 8), transform: float4x4(translation: Vec3(x, y, 0)))
            }
        }
        for i in 0..<n {
            parts.append(MeshPart(name: "panel\(i)", data: cells, material: solarCells))
            parts.append(MeshPart(name: "panel\(i)", data: back, material: panelBack))
        }
        return parts
    }

    // MARK: window

    /// Fused-silica window set in a machined frame, axis +X (flush on a cabin's skin, centred on the origin).
    static func window(_ p: CraftPart) -> [MeshPart] {
        let r = Float(max(p.radius, 0.1))
        var frame = MeshData(), glass = MeshData(), seal = MeshData()
        let toX = float4x4(rotationAxis: Vec3(0, 0, 1), angle: -.pi / 2)        // lathe +Y → +X
        frame.append(MeshBuilder.lathe([SIMD2(r * 0.92, 0.07), SIMD2(r + 0.1, 0.07), SIMD2(r + 0.13, 0.03), SIMD2(r + 0.13, 0)],
                                       segments: 40, creaseDegrees: 30), transform: toX)
        for k in 0..<12 {
            let a = Float(k) / 12 * 2 * .pi
            frame.append(xCylinder(radius: 0.012, from: 0.065, to: 0.085, y: (r + 0.065) * sinf(a), z: (r + 0.065) * cosf(a), segments: 6))
        }
        seal.append(MeshBuilder.lathe([SIMD2(r * 0.92, 0.062), SIMD2(r * 0.92, 0.035)], segments: 40), transform: toX)
        glass.append(MeshBuilder.lathe([SIMD2(0, 0.045), SIMD2(r * 0.93, 0.045)], segments: 40), transform: toX)
        return [
            MeshPart(name: "windowFrame", data: frame, material: aluminium),
            MeshPart(name: "windowSeal", data: seal, material: Material.blackPlastic),
            MeshPart(name: "windowGlass", data: glass, material: windowGlass),
        ]
    }

    // MARK: satellite bus

    /// Octagonal satellite bus in gold MLI: radiator panels, star trackers, thrusters, sun sensors, a separation ring
    /// at the base and a payload deck on top (arrays and dishes attach to its sides).
    static func satBus(_ p: CraftPart) -> [MeshPart] {
        let r = Float(max(p.radius, 0.3)), h = Float(max(p.height, 0.4))
        var body = MeshData(), rad = MeshData(), dark = MeshData(), ring = MeshData(), deck = MeshData()
        let rf = r * 0.96
        body.append(MeshBuilder.lathe([SIMD2(0, h - 0.04), SIMD2(rf - 0.03, h - 0.04), SIMD2(rf, h - 0.07), SIMD2(rf, 0.12), SIMD2(rf - 0.03, 0.09), SIMD2(0, 0.09)],
                                      segments: 8, creaseDegrees: 20))
        // radiators: silver panels on two opposite faces with heat-pipe ribs
        let faceR = rf * cosf(.pi / 8)
        for s in [Float(1), -1] {
            rad.append(MeshBuilder.box(size: Vec3(0.02, h * 0.7, faceR * 0.75)), transform: float4x4(translation: Vec3(s * (faceR + 0.01), h * 0.5, 0)))
            for k in -2...2 {
                rad.append(MeshBuilder.box(size: Vec3(0.012, h * 0.66, 0.015)),
                           transform: float4x4(translation: Vec3(s * (faceR + 0.025), h * 0.5, Float(k) * faceR * 0.14)))
            }
        }
        // star trackers (two, with baffles) and sun sensors on the top deck
        deck.append(MeshBuilder.cylinder(radius: rf * 0.98, height: 0.04, segments: 8), transform: float4x4(translation: Vec3(0, h - 0.02, 0)))
        for (k, a) in [Float(0.6), 2.2].enumerated() {
            let pos = Vec3(cosf(a) * r * 0.55, h + 0.09, sinf(a) * r * 0.55)
            dark.append(MeshBuilder.box(size: Vec3(0.12, 0.12, 0.12)), transform: float4x4(translation: pos))
            dark.append(MeshBuilder.lathe([SIMD2(0.05, 0.26), SIMD2(0.08, 0.26), SIMD2(0.05, 0)], segments: 16),
                        transform: float4x4(translation: pos + Vec3(0, 0.05, 0)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: 0.4 + Float(k) * 0.3))
        }
        for a in stride(from: Float(0), to: 2 * .pi, by: .pi / 2) {
            dark.append(MeshBuilder.box(size: Vec3(0.05, 0.03, 0.05)), transform: float4x4(translation: Vec3(cosf(a + 0.4) * r * 0.8, h + 0.015, sinf(a + 0.4) * r * 0.8)))
        }
        // thruster clusters at four lower corners (nozzles pointing out and down)
        for a in stride(from: Float.pi / 8, to: 2 * .pi, by: .pi / 2) {
            let base = Vec3(cosf(a) * rf, 0.22, sinf(a) * rf)
            for (dy, tilt) in [(Float(0), Float(0.6)), (0.12, -0.2)] {
                let nozzle = MeshBuilder.lathe([SIMD2(0.012, 0), SIMD2(0.03, -0.07)], segments: 10)
                dark.append(nozzle, transform: float4x4(translation: base + Vec3(0, dy, 0)) * float4x4(rotationAxis: Vec3(-sinf(a), 0, cosf(a)), angle: .pi / 2 + tilt))
            }
        }
        // separation ring + adapter cone at the base
        ring.append(MeshBuilder.lathe([SIMD2(r * 0.62, 0.12), SIMD2(r * 0.66, 0.05), SIMD2(r * 0.66, 0), SIMD2(r * 0.56, 0)], segments: 48))
        for k in 0..<12 {
            let a = Float(k) / 12 * 2 * .pi
            ring.append(MeshBuilder.box(size: Vec3(0.05, 0.05, 0.03)), transform: float4x4(translation: Vec3(cosf(a) * r * 0.67, 0.03, sinf(a) * r * 0.67)))
        }
        return [
            MeshPart(name: "busMLI", data: body, material: mli),
            MeshPart(name: "busRadiators", data: rad, material: mliSilver),
            MeshPart(name: "busDeck", data: deck, material: panelBack),
            MeshPart(name: "busKit", data: dark, material: darkSteel),
            MeshPart(name: "busRing", data: ring, material: aluminium),
        ]
    }

    // MARK: antenna dish

    /// High-gain dish on a mast: gimbal on the skin, mast out along +X, parabolic reflector facing +X with a feed
    /// horn held at the focus by three struts.
    static func antenna(_ p: CraftPart) -> [MeshPart] {
        let R = Float(max(p.radius, 0.15))
        let mast: Float = 0.7
        let f = R * 0.42                                              // focal length
        var dish = MeshData(), mastM = MeshData(), feed = MeshData()
        let toX = float4x4(translation: Vec3(mast, 0, 0)) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: -.pi / 2)
        var prof: [SIMD2<Float>] = []
        for i in 0...10 {
            let rr = R * Float(10 - i) / 10
            prof.append(SIMD2(rr, rr * rr / (4 * f)))
        }
        dish.append(MeshBuilder.lathe(prof, segments: 48, creaseDegrees: 50), transform: toX)
        dish.append(MeshBuilder.lathe([SIMD2(R + 0.02, R * R / (4 * f) + 0.02), SIMD2(R + 0.02, R * R / (4 * f) - 0.03)], segments: 48), transform: toX)
        mastM.append(xCylinder(radius: 0.06, from: 0, to: mast, segments: 14))
        mastM.append(MeshBuilder.box(size: Vec3(0.18, 0.24, 0.24)), transform: float4x4(translation: Vec3(0.09, 0, 0)))
        mastM.append(xCylinder(radius: 0.12, from: mast - 0.1, to: mast + 0.02, segments: 18))
        let focus = Vec3(mast + f, 0, 0)
        for k in 0..<3 {
            let a = Float(k) / 3 * 2 * .pi
            let rim = Vec3(mast + R * R / (4 * f) * 0.9, R * 0.9 * sinf(a), R * 0.9 * cosf(a))
            feed.append(MeshBuilder.tube(points: [rim, focus], radius: 0.012, radialSegments: 6, samplesPerSpan: 1))
        }
        feed.append(MeshBuilder.lathe([SIMD2(0.03, 0.1), SIMD2(0.07, -0.05), SIMD2(0.07, -0.08), SIMD2(0, -0.08)], segments: 16),
                    transform: float4x4(translation: focus) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: -.pi / 2))
        return [
            MeshPart(name: "antennaDishInner", data: dish, material: panelBack),
            MeshPart(name: "antennaMast", data: mastM, material: darkSteel),
            MeshPart(name: "antennaFeed", data: feed, material: aluminium),
        ]
    }
}

// MARK: RCS thruster kinds (RCSStyle). Part frame: origin on the parent's skin, +X out, +Y up, +Z along the skin.
// Every nozzle sits on RCSStyle.localPorts and points along its exhaust, so the gas leaves exactly where it is drawn.
extension CraftMesh {
    /// Rotation taking +Y onto `dir` (unit).
    static func yTo(_ dir: Vec3) -> float4x4 {
        let up = Vec3(0, 1, 0)
        let axis = simd_cross(up, dir)
        let s = simd_length(axis)
        if s > 1e-5 { return float4x4(rotationAxis: axis / s, angle: atan2f(s, simd_dot(up, dir))) }
        return simd_dot(up, dir) < 0 ? float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi) : matrix_identity_float4x4
    }
    /// A small bell along +Y from its throat (y = 0) to its exit (y = length), with a dark mouth just inside the lip.
    static func smallBell(throat rt: Float, exit re: Float, length L: Float) -> MeshData {
        MeshBuilder.lathe([SIMD2(0, L - 0.015), SIMD2(re * 0.86, L - 0.01), SIMD2(re, L), SIMD2(rt * 1.1, L * 0.25),
                           SIMD2(rt, 0), SIMD2(0, 0)], segments: 16, creaseDegrees: 40)
    }

    static func rcsStyled(_ st: RCSStyle) -> [MeshPart] {
        var body = MeshData(), nozzles = MeshData(), trim = MeshData()
        let ports = st.localPorts
        switch st {
        case .quad:
            return rcsPod()
        case .flush:
            // Starship style: a thin plate set into the skin (a hair proud so it never z-fights the tank), with five
            // dark scarfed port holes. Nothing sticks out into the airflow.
            body.append(MeshBuilder.box(size: Vec3(0.02, 0.62, 0.62)), transform: float4x4(translation: Vec3(0.004, 0, 0)))
            for q in ports {
                let pos = Vec3(Float(q.position.x), Float(q.position.y), Float(q.position.z))
                let ex = simd_normalize(Vec3(Float(q.exhaust.x), Float(q.exhaust.y), Float(q.exhaust.z)))
                // the port: a short dark throat tube through the plate, its rim flush with the plate face
                nozzles.append(MeshBuilder.cylinder(radius: 0.045, height: 0.05, segments: 14),
                               transform: float4x4(translation: pos + Vec3(0.012, 0, 0)) * yTo(ex))
                trim.append(MeshBuilder.torus(major: 0.055, minor: 0.008, majorSegments: 16, minorSegments: 6),
                            transform: float4x4(translation: pos + Vec3(0.016, 0, 0)) * yTo(Vec3(1, 0, 0)))
            }
            return [
                MeshPart(name: "rcsPlate", data: body, material: titanium),
                MeshPart(name: "rcsPorts", data: nozzles, material: darkSteel),
                MeshPart(name: "rcsPortRims", data: trim, material: aluminium),
            ]
        case .linear:
            // one nozzle on a round boss: the bell's exit is the port
            body.append(MeshBuilder.cylinder(radius: 0.11, height: 0.06, segments: 20),
                        transform: float4x4(translation: Vec3(0.03, 0, 0)) * yTo(Vec3(1, 0, 0)))
            for q in ports {
                let pos = Vec3(Float(q.position.x), Float(q.position.y), Float(q.position.z))
                let ex = simd_normalize(Vec3(Float(q.exhaust.x), Float(q.exhaust.y), Float(q.exhaust.z)))
                let L: Float = 0.07
                nozzles.append(smallBell(throat: 0.025, exit: 0.055, length: L), transform: float4x4(translation: pos - ex * L) * yTo(ex))
            }
            trim.append(MeshBuilder.cylinder(radius: 0.035, height: 0.05, segments: 12),
                        transform: float4x4(translation: Vec3(0.07, 0, 0)) * yTo(Vec3(1, 0, 0)))
            return [
                MeshPart(name: "rcsBoss", data: body, material: whitePaint),
                MeshPart(name: "rcsNozzles", data: nozzles, material: darkSteel),
                MeshPart(name: "rcsValve", data: trim, material: titanium),
            ]
        case .biprop:
            // Apollo / Dragon-like quad: a rounded cowling on a base plate, four bells at its ends, a gold heater band
            let cowl = MeshBuilder.lathe([SIMD2(0, 0.46), SIMD2(0.12, 0.44), SIMD2(0.19, 0.36), SIMD2(0.21, 0.0),
                                          SIMD2(0.19, -0.36), SIMD2(0.12, -0.44), SIMD2(0, -0.46)], segments: 24, creaseDegrees: 50)
            // the cowl is a lathe about Y, flattened against the skin: squash it in X and push it out
            let squash = float4x4(diagonal: Vec4(0.62, 1, 1, 1))
            body.append(cowl, transform: float4x4(translation: Vec3(0.16, 0, 0)) * squash)
            body.append(MeshBuilder.box(size: Vec3(0.04, 0.9, 0.5)), transform: float4x4(translation: Vec3(0.02, 0, 0)))
            trim.append(MeshBuilder.cylinder(radius: 0.212, height: 0.08, segments: 24, capped: false),
                        transform: float4x4(translation: Vec3(0.16, 0.1, 0)) * squash)
            for q in ports {
                let pos = Vec3(Float(q.position.x), Float(q.position.y), Float(q.position.z))
                let ex = simd_normalize(Vec3(Float(q.exhaust.x), Float(q.exhaust.y), Float(q.exhaust.z)))
                let L: Float = 0.16
                nozzles.append(smallBell(throat: 0.028, exit: 0.07, length: L), transform: float4x4(translation: pos - ex * L) * yTo(ex))
            }
            return [
                MeshPart(name: "rcsCowl", data: body, material: whitePaint),
                MeshPart(name: "rcsHeater", data: trim, material: mli),
                MeshPart(name: "rcsNozzles", data: nozzles, material: darkSteel),
            ]
        }
    }
}
