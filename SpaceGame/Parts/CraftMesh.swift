import simd
import Foundation

/// Procedural meshes for builder parts (CraftPart), in the part's own frame (origin on the axis at its base, +Y up;
/// engines hang down from their mount plane at y = 0; RCS pods face +X). Real dimensions (1 unit = 1 m).
/// Built on demand by the renderer and cached by `key` (a resize makes a new key).
enum CraftMesh {
    // MARK: materials
    static let stainless = StackMesh.stainless
    static let blackPaint = Material(baseColor: Vec3(0.06, 0.06, 0.065), metallic: 0.0, roughness: 0.5, kind: .paint)
    static let carbon = Material(baseColor: Vec3(0.09, 0.09, 0.10), metallic: 0.2, roughness: 0.32, kind: .standard)
    /// Skin material for a part's chosen finish (nil = the part's automatic default `d`).
    static func skin(_ p: CraftPart, default d: Material) -> Material {
        switch p.finish {
        case .none: return d
        case .some(.stainless): return p.kind == .tank && p.propellant.cryoFuel ? cryoSteel : stainless
        case .some(.white): return whitePaint
        case .some(.black): return blackPaint
        case .some(.carbon): return carbon
        }
    }
    static let weld = StackMesh.weld
    static let darkSteel = StackMesh.stainlessDark
    /// Kerolox stages: white-painted (Falcon 9 / Saturn style).
    static let whitePaint = Material(baseColor: Vec3(0.86, 0.86, 0.84), metallic: 0.0, roughness: 0.42, kind: .paint)
    /// Hydrolox stages: orange spray-on foam insulation (SLS core / Shuttle ET).
    static let sofi = Material(baseColor: Vec3(0.80, 0.38, 0.10), metallic: 0.0, roughness: 0.86, kind: .standard)
    /// Cryogenic stainless skin that frosts when loaded (kind 14, PBR.metal: frost amount in extra.y).
    static let cryoSteel = Material(baseColor: Vec3(0.74, 0.73, 0.71), metallic: 1.0, roughness: 0.27, kind: .craftCryo)
    static let gold = Material(baseColor: Vec3(0.83, 0.62, 0.22), metallic: 1.0, roughness: 0.32, kind: .standard)
    static let solar = Material(baseColor: Vec3(0.05, 0.08, 0.18), metallic: 0.3, roughness: 0.25, kind: .standard)

    /// Cache key: everything the geometry depends on (cm resolution). half: 0 whole, 1 fairing +X half, 2 −X half.
    static func key(_ p: CraftPart, half: Int = 0) -> String {
        let d = Int((p.diameter * 100).rounded()), h = Int((p.height * 100).rounded())
        let a = Int((p.aftSkirt * 100).rounded()), f = Int((p.forwardSkirt * 100).rounded())
        return "\(p.kind.rawValue)|\(d)|\(h)|\(a)|\(f)|\(p.propellant.rawValue)|\(p.engine?.rawValue ?? "-")|\(half)|\(p.finish?.rawValue ?? "auto")|\(p.rcsStyle?.rawValue ?? "")|\(tileKey(p))"
    }
    /// Heat shield tiles in the cache key (0.1° / 1 cm steps, as Craft.applyHeatShield rounds them).
    static func tileKey(_ p: CraftPart) -> String {
        guard let t = p.tiles else { return "" }
        return "t\(Int((t.azimuth * 573).rounded()))/\(Int((t.arc * 573).rounded()))/\(Int((t.rowPhase * 100).rounded()))"
    }

    /// Parts built for `p`. `half` (fairings only): 1 = +X half, 2 = −X half (flight, after separation).
    static func build(_ p: CraftPart, half: Int = 0) -> [MeshPart] {
        // one-side heat shield tiles over the part's skin (not on the builder's cut-open view)
        let base = buildPart(p, half: half)
        return half == 0 && p.tiles != nil && p.kind != .flap ? base + tiles(p) : base
    }

    private static func buildPart(_ p: CraftPart, half: Int) -> [MeshPart] {
        switch p.kind {
        case .tank: return half == cutawayHalf ? tankCutaway(p) : tank(p)
        case .engine: return engine(p.engine ?? .raptor3)
        case .noseCone: return nose(p)
        case .fairing: return fairing(p, half: half)
        case .payload: return payload(p)
        case .decoupler: return decoupler(p)
        case .interstage: return interstage(p)
        case .rcs: return p.rcsKind == .quad ? rcsPod() : rcsStyled(p.rcsKind)
        case .rcsTank: return copv(radius: Float(p.radius), length: Float(p.height), finish: p.finish)
        case .gridFin: return gridFin(p)
        case .landingLeg: return landingLeg(p)
        case .catchPin: return catchPin(p)
        case .solarArray: return solarArray(p)
        case .crewCabin: return crewCabin(p, cutaway: half == cutawayHalf)
        case .window: return window(p)
        case .satBus: return satBus(p)
        case .antenna: return antenna(p)
        case .flap: return flap(p)
        }
    }

    static let weldPitch: Float = 1.83
    static let bead: Float = 0.02

    /// Circumferential weld beads + one staggered vertical seam per ring (stainless sheet construction).
    static func addWelds(_ m: inout MeshData, radius r: Float, from y0: Float, to y1: Float) {
        guard y1 - y0 > 0.5 else { return }
        let segs = max(24, min(96, Int(r * 22)))
        var y = y0 + weldPitch
        var k = 0
        while y < y1 - 0.1 {
            m.append(MeshBuilder.torus(major: r + 0.004, minor: bead, majorSegments: segs, minorSegments: 4), transform: float4x4(translation: Vec3(0, y, 0)))
            let a = Float(k) * 2.4 + 0.7
            let p0 = Vec3(sinf(a) * (r + 0.004), y - weldPitch, cosf(a) * (r + 0.004))
            m.append(MeshBuilder.beam(from: p0, to: Vec3(p0.x, y, p0.z), width: bead * 1.6))
            y += weldPitch
            k += 1
        }
    }

    // MARK: tank

    static func tank(_ p: CraftPart) -> [MeshPart] {
        let r = Float(p.radius)
        let a = Float(p.aftSkirt), h = Float(p.height), f = Float(p.forwardSkirt)
        let top = a + h + f
        let segs = max(32, min(128, Int(r * 26)))
        var skin = MeshData(), welds = MeshData(), dark = MeshData(), fittings = MeshData()
        let domeH = min(r * 0.32, h * 0.3)
        // outer barrel over the whole length (skirts included), lips at both ends
        skin.append(MeshBuilder.lathe([SIMD2(r - 0.03, top), SIMD2(r, top - 0.03), SIMD2(r, 0.03), SIMD2(r - 0.03, 0)], segments: segs))
        // forward dome: exposed when there is no forward skirt (Starship-like), else hidden inside the skirt
        var fd: [SIMD2<Float>] = [SIMD2(0, a + h + domeH)]
        for i in 1...8 {
            let t = Float(i) / 8
            fd.append(SIMD2(r * sinf(t * .pi / 2) * 0.995, a + h + domeH * cosf(t * .pi / 2)))
        }
        if f < 0.05 { skin.append(MeshBuilder.lathe(fd, segments: segs)) }
        else {
            // open forward skirt: inner wall + the dome inside
            dark.append(MeshBuilder.lathe([SIMD2(r - 0.04, a + h), SIMD2(r - 0.04, top)], segments: segs))
            dark.append(MeshBuilder.lathe(fd, segments: segs))
        }
        // aft end: thrust plate / heat shield under the tank (engines hang below), or the aft dome when no skirt
        if a > 0.05 {
            dark.append(MeshBuilder.lathe([SIMD2(r - 0.04, 0.0), SIMD2(r - 0.04, a)], segments: segs))         // skirt inner wall
            dark.append(MeshBuilder.lathe([SIMD2(r - 0.05, 0.0), SIMD2(0, 0.0)], segments: segs))               // heat shield (faces down)
        } else {
            var ad: [SIMD2<Float>] = []
            for i in 0...8 {
                let t = Float(i) / 8
                ad.append(SIMD2(r * cosf(t * .pi / 2) * 0.995, -domeH * sinf(t * .pi / 2) + 0.0))
            }
            skin.append(MeshBuilder.lathe(ad, segments: segs))
        }
        addWelds(&welds, radius: r, from: 0, to: top)
        // thicker doubler band at the skirt / barrel joints
        if a > 0.05 { welds.append(MeshBuilder.lathe([SIMD2(r + 0.015, a + 0.12), SIMD2(r + 0.015, a - 0.12)], segments: segs)) }
        if f > 0.05 { welds.append(MeshBuilder.lathe([SIMD2(r + 0.015, a + h + 0.12), SIMD2(r + 0.015, a + h - 0.12)], segments: segs)) }
        // cable raceway on +Z with pressurisation lines, brackets every second weld ring (only on real-size tanks)
        if r > 0.8 && top > 3 {
            let rw: Float = min(0.34, r * 0.1), rd: Float = min(0.18, r * 0.06)
            let len = top - 1.0
            fittings.append(MeshBuilder.box(size: Vec3(rw, len, rd)), transform: float4x4(translation: Vec3(0, 0.5 + len / 2, r + rd / 2)))
            var y: Float = 1.2
            while y < top - 0.8 {
                fittings.append(MeshBuilder.box(size: Vec3(rw + 0.14, 0.1, rd + 0.05)), transform: float4x4(translation: Vec3(0, y, r + rd / 2)))
                y += weldPitch * 2
            }
            for (k, x) in [Float(-0.36), 0.36].enumerated() where r > 1.5 {
                fittings.append(MeshBuilder.tube(points: [Vec3(x * r / 2.9, 0.6, r + 0.06), Vec3(x * r / 2.9, top * 0.5, r + 0.06), Vec3(x * r / 2.9, top - 0.3, r + 0.06)],
                                                 radius: 0.045 - Float(k) * 0.01, radialSegments: 10, samplesPerSpan: 4))
            }
            // with heat tiles on, the raceway moves to the bare (leeward) side, opposite the tiles
            let race = racewayAzimuth(p)
            if race != .pi / 2 {
                var turned = MeshData()
                turned.append(fittings, transform: float4x4(rotationAxis: Vec3(0, 1, 0), angle: .pi / 2 - race))
                fittings = turned
            }
        }
        let autoMat: Material
        switch p.propellant {
        case .methalox: autoMat = cryoSteel
        case .kerolox: autoMat = whitePaint
        case .hydrolox: autoMat = sofi
        }
        let skinMat: Material = CraftMesh.skin(p, default: autoMat)
        return [
            MeshPart(name: "tankSkin", data: skin, material: skinMat),
            MeshPart(name: "tankWelds", data: welds, material: (p.finish ?? (p.propellant == .methalox ? .stainless : .white)) == .stainless ? weld : skinMat),
            MeshPart(name: "tankAft", data: dark, material: StackMesh.heatShield),
            MeshPart(name: "tankFittings", data: fittings, material: darkSteel),
        ]
    }

    // MARK: engines (origin = mount plane, hangs down −Y)

    static func engine(_ e: EngineModel) -> [MeshPart] {
        let d = e.def
        let lk = EngineLook.bell(e)          // throat / bell-top numbers shared with the plume and the liner glow
        if let ds = EngineDetailMesh.design(e) { return EngineDetailMesh.build(ds) }
        switch e {
        case .raptor3:
            return StackMesh.scaledRaptor(Float(d.exitDiameterM / 2) / RaptorMesh.exitRadius)
        case .raptor3Vac:
            var c = StackMeshConfig.standard
            c.rvacHeight = Float(d.heightM)
            c.rvacExitDiameter = Float(d.exitDiameterM)
            return StackMesh.rvac(c)
        case .merlin1D:
            return bellEngine(exitR: Float(d.exitDiameterM / 2), height: Float(d.heightM), throatR: lk.throatRadius, headR: 0.30, bellTop: lk.liner.y,
                              bell: Material(baseColor: Vec3(0.10, 0.10, 0.11), metallic: 0.3, roughness: 0.55, kind: .nozzle), turbopump: true)
        case .merlinVac:
            return bellEngine(exitR: Float(d.exitDiameterM / 2), height: Float(d.heightM), throatR: lk.throatRadius, headR: 0.30, bellTop: lk.liner.y,
                              bell: Material(baseColor: Vec3(0.20, 0.19, 0.19), metallic: 0.8, roughness: 0.45, kind: .brushed), turbopump: true)
        case .rs25:
            return bellEngine(exitR: Float(d.exitDiameterM / 2), height: Float(d.heightM), throatR: lk.throatRadius, headR: 0.55, bellTop: lk.liner.y,
                              bell: Material(baseColor: Vec3(0.55, 0.52, 0.48), metallic: 1.0, roughness: 0.38, kind: .brushed), turbopump: false)
        case .j2x:
            return bellEngine(exitR: Float(d.exitDiameterM / 2), height: Float(d.heightM), throatR: lk.throatRadius, headR: 0.45, bellTop: lk.liner.y,
                              bell: Material(baseColor: Vec3(0.12, 0.12, 0.13), metallic: 0.4, roughness: 0.5, kind: .nozzle), turbopump: true)
        default:
            // detailed engines are built above; this keeps the switch total
            return bellEngine(exitR: Float(d.exitDiameterM / 2), height: Float(d.heightM), throatR: lk.throatRadius, headR: 0.3, bellTop: lk.liner.y,
                              bell: Material.nozzleBlack, turbopump: true)
        }
    }

    /// Drawn throat radius / liner depth map: EngineLook.bell (one source for the stand, TSR and crafts).
    static func throatRadius(_ e: EngineModel) -> Float { EngineLook.bell(e).throatRadius }
    static func linerRange(_ e: EngineModel) -> SIMD2<Float> { EngineLook.bell(e).liner }

    /// Generic bell engine: gimbal block, powerhead, chamber, bell (outer + glowing liner), feed ducts.
    static func bellEngine(exitR: Float, height H: Float, throatR: Float, headR: Float, bellTop: Float, bell bellMat: Material,
                           turbopump: Bool) -> [MeshPart] {
        var block = MeshData(), head = MeshData(), coated = MeshData(), bellM = MeshData(), liner = MeshData()
        block.append(MeshBuilder.lathe([SIMD2(0, 0), SIMD2(0.13, 0), SIMD2(0.13, -0.22), SIMD2(0.2, -0.25)], segments: 40))
        head.append(MeshBuilder.lathe([SIMD2(0.2, -0.25), SIMD2(headR, -0.3), SIMD2(headR, bellTop * 0.55), SIMD2(headR * 0.8, bellTop * 0.6),
                                       SIMD2(throatR * 1.6, bellTop * 0.85), SIMD2(throatR, bellTop)], segments: 48))
        if turbopump {
            // side-mounted turbopump + exhaust duct (gas-generator engines)
            coated.append(MeshBuilder.cylinder(radius: headR * 0.55, height: abs(bellTop) * 0.5, segments: 24),
                          transform: float4x4(translation: Vec3(headR * 1.25, bellTop * 0.45, 0)))
            coated.append(MeshBuilder.tube(points: [Vec3(headR * 1.25, bellTop * 0.7, 0), Vec3(headR * 1.5, bellTop - 0.2, 0.1),
                                                    Vec3(exitR * 0.75, -H * 0.62, 0.15)], radius: 0.06))
        } else {
            for s in [Float(-1), 1] {
                coated.append(MeshBuilder.tube(points: [Vec3(s * headR, -0.4, 0.2), Vec3(s * headR * 1.2, bellTop * 0.6, 0.3), Vec3(s * throatR * 2.2, bellTop - 0.1, 0.2)],
                                               radius: 0.08))
            }
        }
        coated.append(MeshBuilder.torus(major: throatR * 1.7, minor: 0.04, majorSegments: 40, minorSegments: 8), transform: float4x4(translation: Vec3(0, bellTop - 0.15, 0)))
        var outer: [SIMD2<Float>] = [], inner: [SIMD2<Float>] = []
        let n = 30
        for i in 0...n {
            let t = Float(i) / Float(n)
            outer.append(SIMD2(StackMesh.rvacBellRadius(t, throat: throatR, exit: exitR), bellTop - t * (H + bellTop)))
        }
        outer.append(SIMD2(exitR - 0.02, -H))
        for i in stride(from: n, through: 0, by: -1) {
            let t = Float(i) / Float(n)
            inner.append(SIMD2(StackMesh.rvacBellRadius(t, throat: throatR, exit: exitR) - 0.02, bellTop - t * (H + bellTop)))
        }
        inner.append(SIMD2(0, bellTop + 0.2))
        let span = max(H + bellTop, 0.1)
        let heatFn: (Float) -> Float = { y in 0.5 + 0.5 * clampf((y + H) / span, 0, 1) }
        let segs = max(48, min(96, Int(exitR * 60)))
        bellM.append(MeshBuilder.lathe(outer, segments: segs, creaseDegrees: 40, heat: heatFn, detail: 2))
        liner.append(MeshBuilder.lathe(inner, segments: segs, creaseDegrees: 40, heat: heatFn,
                                       aoFn: { _, y in 0.35 + 0.65 * clampf((bellTop - 0.1 - y) / max(span * 0.6, 0.1), 0, 1) }))
        // hat-band stiffeners on big bells
        if exitR > 1 {
            for t in [Float(0.4), 0.75] {
                let yy = bellTop - t * (H + bellTop)
                coated.append(MeshBuilder.torus(major: StackMesh.rvacBellRadius(t, throat: throatR, exit: exitR) + 0.01, minor: 0.03,
                                                majorSegments: segs, minorSegments: 6), transform: float4x4(translation: Vec3(0, yy, 0)))
            }
        }
        return [
            MeshPart(name: "block", data: block, material: .polishedSteel),
            MeshPart(name: "head", data: head, material: .darkSteel),
            MeshPart(name: "coated", data: coated, material: .coatedBlack),
            MeshPart(name: "bell", data: bellM, material: bellMat),
            MeshPart(name: "nozzleInner", data: liner,
                     material: Material(baseColor: Vec3(0.20, 0.17, 0.15), metallic: 1.0, roughness: 0.55, kind: .nozzleInterior)),
        ]
    }

    // MARK: nose / fairing

    /// Tangent ogive (r, y) tip → base with a blunted tip; `cyl` straight barrel below it.
    static func ogive(radius R: Float, length L: Float, cylinder cyl: Float, tip: Float) -> [SIMD2<Float>] {
        let rho = (R * R + L * L) / (2 * R)
        func og(_ x: Float) -> Float { sqrtf(max(rho * rho - x * x, 0)) + R - rho }
        var xCut = L
        for i in 0...300 {
            let x = L * Float(i) / 300
            if og(x) <= tip { xCut = x; break }
        }
        let capH = L - xCut
        var prof: [SIMD2<Float>] = []
        for i in 0...4 {
            let a = Float(i) / 4 * (.pi / 2)
            prof.append(SIMD2(tip * sinf(a), cyl + xCut + capH * cosf(a)))
        }
        for i in 1...24 {
            let x = xCut * (1 - Float(i) / 24)
            prof.append(SIMD2(og(x), cyl + x))
        }
        prof.append(SIMD2(R, 0))
        return prof
    }

    static func nose(_ p: CraftPart) -> [MeshPart] {
        let R = Float(p.radius), L = Float(p.height)
        let prof = ogive(radius: R, length: L, cylinder: 0, tip: min(0.25, R * 0.08))
        var skin = MeshData(), welds = MeshData(), dark = MeshData()
        let segs = max(32, min(128, Int(R * 26)))
        skin.append(MeshBuilder.lathe(prof, segments: segs))
        dark.append(MeshBuilder.lathe([SIMD2(R - 0.04, 0), SIMD2(0, 0.0)], segments: segs))
        var y = weldPitch
        while y < L - 1 {
            let rr = StackMesh.profileRadius(prof, at: y) + 0.006
            welds.append(MeshBuilder.lathe([SIMD2(rr, y + 0.02), SIMD2(rr, y - 0.02)], segments: segs))
            y += weldPitch
        }
        // nose-cone chines (Starship-style aero strakes) on big noses
        if R > 2 {
            for s in [Float(-1), 1] {
                let pts: [Vec3] = [Vec3(s * (R + 0.05), 0.3, 0), Vec3(s * (StackMesh.profileRadius(prof, at: L * 0.45) + 0.05), L * 0.45, 0)]
                welds.append(MeshBuilder.beam(from: pts[0], to: pts[1], width: 0.12))
            }
        }
        return [
            MeshPart(name: "noseSkin", data: skin, material: CraftMesh.skin(p, default: stainless)),
            MeshPart(name: "noseWelds", data: welds, material: weld),
            MeshPart(name: "noseBase", data: dark, material: StackMesh.heatShield),
        ]
    }

    static func fairing(_ p: CraftPart, half: Int) -> [MeshPart] {
        let R = Float(p.radius), H = Float(p.height)
        let noseL = Float(p.fairingNoseLength)
        let prof = ogive(radius: R, length: noseL, cylinder: max(H - noseL, 0), tip: min(0.3, R * 0.1))
        let inner: [SIMD2<Float>] = prof.reversed().map { (q: SIMD2<Float>) -> SIMD2<Float> in SIMD2<Float>(max(q.x - 0.04, 0), q.y) }
        let gap: Float = 0.006
        let segs = max(24, min(64, Int(R * 13)))
        var skin = MeshData(), welds = MeshData()
        let halves: [(Float, Float)] = half == 1 ? [(0, .pi)] : (half == 2 ? [(.pi, 2 * .pi)] : [(0, .pi), (.pi, 2 * .pi)])
        for (a0, a1) in halves {
            skin.append(StackMesh.latheArc(prof, from: a0 + gap, to: a1 - gap, segments: segs))
            skin.append(StackMesh.latheArc(inner, from: a0 + gap, to: a1 - gap, segments: segs))
            for (a, sgn) in [(a0 + gap, Float(-1)), (a1 - gap, Float(1))] {
                skin.append(StackMesh.edgeWall(outer: prof, inner: Array(inner.reversed()), angle: a, facingSign: sgn))
                let band: Float = 0.035 / R
                let ba = sgn < 0 ? a : a - band
                welds.append(StackMesh.latheArc(prof.map { SIMD2($0.x + 0.012, $0.y) }, from: ba, to: ba + band, segments: 1))
            }
            var y = weldPitch
            while y < H - 1.5 {
                let rr = StackMesh.profileRadius(prof, at: y) + 0.008
                welds.append(StackMesh.latheArc([SIMD2(rr, y + 0.02), SIMD2(rr, y - 0.02)], from: a0 + gap, to: a1 - gap, segments: segs))
                y += weldPitch
            }
            welds.append(StackMesh.latheArc([SIMD2(R + 0.03, 0.16), SIMD2(R + 0.03, 0.0), SIMD2(R - 0.06, 0.0)], from: a0 + gap, to: a1 - gap, segments: segs))
        }
        return [
            MeshPart(name: "fairingSkin", data: skin, material: CraftMesh.skin(p, default: stainless)),
            MeshPart(name: "fairingWelds", data: welds, material: weld),
        ]
    }

    // MARK: payload, separators, RCS

    static func payload(_ p: CraftPart) -> [MeshPart] {
        let R = Float(p.radius), H = Float(p.height)
        var adapter = MeshData(), bus = MeshData(), panels = MeshData(), dish = MeshData()
        let ah = min(0.6, H * 0.25)
        adapter.append(MeshBuilder.lathe([SIMD2(R * 0.45, ah), SIMD2(R * 0.85, 0.05), SIMD2(R * 0.9, 0)], segments: 40))
        let bw = R * 1.1, bh = H - ah
        bus.append(MeshBuilder.box(size: Vec3(bw, bh, bw)), transform: float4x4(translation: Vec3(0, ah + bh / 2, 0)))
        // stowed solar arrays on two sides
        for s in [Float(-1), 1] {
            panels.append(MeshBuilder.box(size: Vec3(0.05, bh * 0.92, bw * 0.9)), transform: float4x4(translation: Vec3(s * (bw / 2 + 0.04), ah + bh / 2, 0)))
        }
        dish.append(MeshBuilder.lathe([SIMD2(0, ah + bh + 0.25), SIMD2(R * 0.35, ah + bh + 0.08), SIMD2(R * 0.38, ah + bh + 0.05)], segments: 32))
        return [
            MeshPart(name: "adapter", data: adapter, material: darkSteel),
            MeshPart(name: "bus", data: bus, material: gold),
            MeshPart(name: "panels", data: panels, material: solar),
            MeshPart(name: "dish", data: dish, material: whitePaint),
        ]
    }

    static func decoupler(_ p: CraftPart) -> [MeshPart] {
        let R = Float(p.radius), H = Float(p.height)
        let segs = max(32, min(128, Int(R * 26)))
        var ring = MeshData(), bolts = MeshData(), band = MeshData()
        ring.append(MeshBuilder.lathe([SIMD2(R * 0.92, H), SIMD2(R, H - 0.02), SIMD2(R, 0.02), SIMD2(R * 0.92, 0)], segments: segs))
        ring.append(MeshBuilder.lathe([SIMD2(R * 0.92, 0), SIMD2(R * 0.92, H)], segments: segs))
        band.append(MeshBuilder.lathe([SIMD2(R + 0.012, H * 0.56), SIMD2(R + 0.012, H * 0.44)], segments: segs))   // separation joint
        let n = max(12, Int(R * 10))
        for i in 0..<n {
            let a = Float(i) / Float(n) * 2 * .pi
            bolts.append(MeshBuilder.bolt(radius: 0.03, height: 0.04),
                         transform: float4x4(translation: Vec3(sinf(a) * (R + 0.01), H * 0.7, cosf(a) * (R + 0.01)))
                            * float4x4(rotationAxis: Vec3(0, 1, 0), angle: a) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
        }
        return [
            MeshPart(name: "decouplerRing", data: ring, material: darkSteel),
            MeshPart(name: "decouplerBand", data: band, material: StackMesh.heatShield),
            MeshPart(name: "decouplerBolts", data: bolts, material: .boltSteel),
        ]
    }

    static func interstage(_ p: CraftPart) -> [MeshPart] {
        let R = Float(p.radius), H = Float(p.height)
        let segs = max(32, min(128, Int(R * 26)))
        var skin = MeshData(), welds = MeshData(), fins = MeshData(), dark = MeshData()
        skin.append(MeshBuilder.lathe([SIMD2(R - 0.05, H), SIMD2(R, H - 0.03), SIMD2(R, 0)], segments: segs))
        dark.append(MeshBuilder.lathe([SIMD2(R - 0.05, 0.1), SIMD2(R - 0.05, H)], segments: segs))
        addWelds(&welds, radius: R, from: 0, to: H)
        welds.append(MeshBuilder.torus(major: R - 0.02, minor: 0.04, majorSegments: segs, minorSegments: 6), transform: float4x4(translation: Vec3(0, H - 0.02, 0)))
        // four stowed grid fins near the top (titanium, Falcon-style), only on full-size interstages
        if R > 1.5 && H > 2 {
            for k in 0..<4 {
                let a = Float(k) * .pi / 2 + .pi / 4
                let out = Vec3(sinf(a), 0, cosf(a))
                let rot = float4x4(rotationAxis: Vec3(0, 1, 0), angle: a)
                let c = out * (R + 0.08) + Vec3(0, H - 1.1, 0)
                fins.append(MeshBuilder.box(size: Vec3(1.2, 1.4, 0.12)), transform: float4x4(translation: c) * rot)
                for g in 0..<5 {
                    let x = -0.5 + Float(g) * 0.25
                    fins.append(MeshBuilder.box(size: Vec3(0.03, 1.3, 0.16)),
                                transform: float4x4(translation: c) * rot * float4x4(translation: Vec3(x, 0, 0.02)))
                }
            }
        }
        return [
            MeshPart(name: "interstageSkin", data: skin, material: CraftMesh.skin(p, default: stainless)),
            MeshPart(name: "interstageInner", data: dark, material: darkSteel),
            MeshPart(name: "interstageWelds", data: welds, material: weld),
            MeshPart(name: "gridFins", data: fins, material: Material(baseColor: Vec3(0.42, 0.41, 0.40), metallic: 1.0, roughness: 0.45, kind: .brushed)),
        ]
    }

    /// Cold-gas RCS pod, base on the skin at x = 0, bulging +X; three thruster nozzles.
    /// RCS cold-gas tank (N₂ COPV): a carbon-overwrapped capsule (hemispherical ends, origin at its base, +Y up),
    /// the hoop-wound band darker than the helical-wound domes, two steel mounting straps with clamp blocks, the
    /// polar boss + valve and its feed line. Shared by builder RCS tanks and the TSR stack's COPVs (StackMesh).
    static func copv(radius rIn: Float, length lIn: Float, finish: PartFinish? = nil) -> [MeshPart] {
        let r: Float = max(rIn, 0.12)
        let L: Float = max(lIn, 2 * r + 0.05)
        let segs: Int = max(24, min(64, Int(r * 48)))
        var domes = MeshData(), band = MeshData(), straps = MeshData(), boss = MeshData()
        // helical-wound domes: lathe profile from the top pole down to the barrel start, and the mirror at the bottom
        let n = 10
        var top: [SIMD2<Float>] = []
        var bot: [SIMD2<Float>] = []
        for i in 0...n {
            let a: Float = Float(i) / Float(n) * Float.pi / 2
            top.append(SIMD2(r * sinf(a), L - r + r * cosf(a)))
        }
        for i in 0...n {
            let a: Float = Float.pi / 2 + Float(i) / Float(n) * Float.pi / 2
            bot.append(SIMD2(r * sinf(a), r + r * cosf(a)))
        }
        domes.append(MeshBuilder.lathe(top, segments: segs, creaseDegrees: 60))
        domes.append(MeshBuilder.lathe(bot, segments: segs, creaseDegrees: 60))
        // hoop-wound barrel, slightly proud of the domes' equator (overwrap build-up)
        let rb: Float = r * 1.012
        band.append(MeshBuilder.lathe([SIMD2(r, L - r), SIMD2(rb, L - r - 0.01), SIMD2(rb, r + 0.01), SIMD2(r, r)], segments: segs))
        // mounting straps at a quarter and three quarters of the barrel (or one, on a short tank)
        let barrel: Float = L - 2 * r
        let ys: [Float] = barrel > 0.5 ? [r + barrel * 0.22, r + barrel * 0.78] : [L / 2]
        for y in ys {
            straps.append(MeshBuilder.lathe([SIMD2(rb + 0.012, y + 0.035), SIMD2(rb + 0.012, y - 0.035)], segments: segs))
            straps.append(MeshBuilder.box(size: Vec3(0.05, 0.09, 0.08)), transform: float4x4(translation: Vec3(-(rb + 0.035), y, 0)))
        }
        // polar boss, valve body and the feed line toward the thrusters' manifold
        boss.append(MeshBuilder.cylinder(radius: r * 0.16, height: 0.06, segments: 16), transform: float4x4(translation: Vec3(0, L - 0.01, 0)))
        boss.append(MeshBuilder.box(size: Vec3(0.09, 0.07, 0.07)), transform: float4x4(translation: Vec3(0, L + 0.08, 0)))
        boss.append(MeshBuilder.cylinder(radius: 0.012, height: 0.22, segments: 8),
                    transform: float4x4(translation: Vec3(-0.06, L + 0.08, 0)) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: .pi / 2))
        boss.append(MeshBuilder.cylinder(radius: r * 0.12, height: 0.05, segments: 16), transform: float4x4(translation: Vec3(0, -0.04, 0)))
        var wrap: Material = carbon
        switch finish {
        case .some(.stainless): wrap = stainless
        case .some(.white): wrap = whitePaint
        case .some(.black): wrap = blackPaint
        default: wrap = carbon
        }
        return [
            MeshPart(name: "copvDomes", data: domes, material: wrap),
            MeshPart(name: "copvBand", data: band, material: copvHoop),
            MeshPart(name: "copvStraps", data: straps, material: stainless),
            MeshPart(name: "copvBoss", data: boss, material: darkSteel),
        ]
    }
    /// Hoop-wound overwrap: a touch darker and glossier than the domes' helical layers.
    static let copvHoop = Material(baseColor: Vec3(0.065, 0.065, 0.075), metallic: 0.25, roughness: 0.26, kind: .standard)

    static func rcsPod() -> [MeshPart] {
        var body = MeshData(), nozzles = MeshData()
        let size = Vec3(0.34, 0.8, 0.6)       // out, up, side
        body.append(MeshBuilder.box(size: size), transform: float4x4(translation: Vec3(size.x / 2 - 0.02, 0, 0)))
        let toSide = float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2)      // cylinder axis Y → Z
        let toOut = float4x4(rotationAxis: Vec3(0, 0, 1), angle: .pi / 2)       // cylinder axis Y → X
        for s in [Float(-1), 1] {
            nozzles.append(MeshBuilder.cylinder(radius: 0.07, height: 0.12, segments: 12),
                           transform: float4x4(translation: Vec3(size.x * 0.55, 0, s * (size.z / 2 + 0.05))) * toSide)
            nozzles.append(MeshBuilder.cylinder(radius: 0.06, height: 0.1, segments: 12),
                           transform: float4x4(translation: Vec3(size.x * 0.55, s * (size.y / 2 + 0.04), 0)))
        }
        nozzles.append(MeshBuilder.cylinder(radius: 0.07, height: 0.1, segments: 12), transform: float4x4(translation: Vec3(size.x + 0.03, 0, 0)) * toOut)
        return [
            MeshPart(name: "rcsBody", data: body, material: whitePaint),
            MeshPart(name: "rcsNozzles", data: nozzles, material: .darkSteel),
        ]
    }
}
