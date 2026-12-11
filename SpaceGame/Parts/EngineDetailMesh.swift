import Foundation
import simd

// Detailed parametric engine meshes for the parts-library engines (Halberd, Corvid, Lumen Vac, Ember, Granite,
// Colossus, Pixie, Pixie Vac). Same frame as CraftMesh.engine: origin = mount plane, the engine hangs down −Y.
// Each engine is one EngineDesign (chamber, throat, bell contour from the def's exit / expansion ratio, turbopumps,
// preburner or gas generator, feed and discharge ducts, valves, regen manifold, hat bands, TVC actuators, controller)
// built by one generator, so the stand, the builder, the TSR and flight all draw the same engine (EngineLook rule).
// Tools/parts_preview renders the same shapes on the CPU for the preview pictures.

struct EngineDesign {
    enum Exhaust { case none, duct, manifold, tapOff }
    enum PumpKind { case turbo, electric }
    struct Pump {
        var angle: Float                 // around +Y (0 = +Z), rad
        var dist: Float                  // axis → pump centre (m)
        var top: Float                   // housing top y
        var length: Float
        var radius: Float
        var kind: PumpKind = .turbo
    }
    var H: Float                         // mount plane → exit plane (def.heightM)
    var re: Float                        // exit radius
    var rt: Float                        // throat radius (re / √ε)
    var throatY: Float
    var rc: Float                        // chamber radius
    var chamberTop: Float                // injector face
    var domeTop: Float                   // top of the injector dome
    var mountR: Float                    // gimbal block radius
    var pumps: [Pump]
    var preburner: Bool                  // staged combustion: preburner under each turbine
    var gasGenerator: Bool               // gas generator beside the first pump
    var exhaust: Exhaust
    var regenEnd: Float                  // bell fraction (0 throat … 1 exit) that is regeneratively cooled
    var extStart: Float                  // bell fraction where the nozzle extension (extMat) starts (1 = none)
    var flutes: Int                      // > 0: tube-wall regen section drawn as tubes
    var bands: [Float]                   // hat-band stiffener rings (bell fractions)
    var manifoldT: Float                 // turbine-exhaust manifold position (exhaust == .manifold)
    var bellMat: Material
    var extMat: Material
    var k: Float { max(rc / 0.34, 0.12) } // detail scale (1 = a 2.5 MN class engine)
}

enum EngineDetailMesh {
    static let regenSteel = Material(baseColor: Vec3(0.36, 0.30, 0.26), metallic: 1.0, roughness: 0.42, kind: .brushed)
    static let ablative = Material(baseColor: Vec3(0.045, 0.043, 0.042), metallic: 0.0, roughness: 0.82, kind: .nozzle)
    static let niobium = Material(baseColor: Vec3(0.30, 0.29, 0.30), metallic: 0.9, roughness: 0.38, kind: .nozzle)
    static let carbonExt = Material(baseColor: Vec3(0.06, 0.06, 0.065), metallic: 0.1, roughness: 0.5, kind: .nozzle)
    static let printed = Material(baseColor: Vec3(0.20, 0.20, 0.21), metallic: 0.8, roughness: 0.6, kind: .nozzle)
    static let linerMat = Material(baseColor: Vec3(0.20, 0.17, 0.15), metallic: 1.0, roughness: 0.55, kind: .nozzleInterior)

    /// Design of a detailed engine; nil for the older engines (CraftMesh draws those).
    static func design(_ e: EngineModel) -> EngineDesign? {
        let d = e.def
        let H = Float(d.heightM), re = Float(d.exitDiameterM / 2)
        let rt = re / sqrtf(Float(max(d.expansionRatio, 1)))
        typealias P = EngineDesign.Pump
        switch e {
        case .halberd:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -1.95, rc: 0.34, chamberTop: -1.15, domeTop: -0.85, mountR: 0.30,
                                pumps: [P(angle: .pi / 2, dist: 0.58, top: -0.22, length: 1.05, radius: 0.24)],
                                preburner: true, gasGenerator: false, exhaust: .none, regenEnd: 0.55, extStart: 1, flutes: 0,
                                bands: [0.3, 0.72], manifoldT: 0, bellMat: regenSteel, extMat: regenSteel)
        case .corvid:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -1.35, rc: 0.20, chamberTop: -0.85, domeTop: -0.62, mountR: 0.20,
                                pumps: [P(angle: .pi / 2, dist: 0.36, top: -0.16, length: 0.66, radius: 0.15)],
                                preburner: true, gasGenerator: false, exhaust: .none, regenEnd: 1, extStart: 1, flutes: 0,
                                bands: [0.5], manifoldT: 0, bellMat: Material.nozzleBlack, extMat: Material.nozzleBlack)
        case .lumenVac:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -1.25, rc: 0.30, chamberTop: -0.78, domeTop: -0.52, mountR: 0.26,
                                pumps: [P(angle: .pi / 2, dist: 0.55, top: -0.15, length: 0.7, radius: 0.2),
                                        P(angle: -.pi / 2, dist: 0.5, top: -0.15, length: 0.55, radius: 0.16)],
                                preburner: false, gasGenerator: false, exhaust: .tapOff, regenEnd: 0.16, extStart: 0.16, flutes: 0,
                                bands: [0.38, 0.66, 0.9], manifoldT: 0, bellMat: regenSteel, extMat: niobium)
        case .ember:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -0.85, rc: 0.14, chamberTop: -0.55, domeTop: -0.38, mountR: 0.15,
                                pumps: [P(angle: .pi / 2, dist: 0.3, top: -0.1, length: 0.36, radius: 0.1),
                                        P(angle: -.pi / 2, dist: 0.27, top: -0.12, length: 0.3, radius: 0.08)],
                                preburner: false, gasGenerator: false, exhaust: .none, regenEnd: 0.1, extStart: 0.42, flutes: 0,
                                bands: [0.42, 0.75], manifoldT: 0, bellMat: regenSteel, extMat: carbonExt)
        case .granite:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -2.0, rc: 0.45, chamberTop: -1.25, domeTop: -0.95, mountR: 0.36,
                                pumps: [P(angle: .pi / 2, dist: 0.85, top: -0.3, length: 1.1, radius: 0.3),
                                        P(angle: -.pi / 2, dist: 0.8, top: -0.35, length: 0.9, radius: 0.26)],
                                preburner: false, gasGenerator: true, exhaust: .duct, regenEnd: 0, extStart: 0, flutes: 0,
                                bands: [0.45, 0.8], manifoldT: 0, bellMat: ablative, extMat: ablative)
        case .colossus:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -2.3, rc: 0.55, chamberTop: -1.4, domeTop: -1.05, mountR: 0.42,
                                pumps: [P(angle: .pi / 2, dist: 1.0, top: -0.3, length: 1.4, radius: 0.36)],
                                preburner: false, gasGenerator: true, exhaust: .manifold, regenEnd: 0.42, extStart: 0.42, flutes: 96,
                                bands: [0.22, 0.85], manifoldT: 0.42, bellMat: regenSteel, extMat: Material.nozzleBlack)
        case .pixie:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -0.38, rc: 0.07, chamberTop: -0.24, domeTop: -0.17, mountR: 0.07,
                                pumps: [P(angle: .pi / 2, dist: 0.13, top: -0.04, length: 0.16, radius: 0.045, kind: .electric),
                                        P(angle: -.pi / 2, dist: 0.13, top: -0.04, length: 0.16, radius: 0.045, kind: .electric)],
                                preburner: false, gasGenerator: false, exhaust: .none, regenEnd: 1, extStart: 1, flutes: 0,
                                bands: [], manifoldT: 0, bellMat: printed, extMat: printed)
        case .pixieVac:
            return EngineDesign(H: H, re: re, rt: rt, throatY: -0.40, rc: 0.07, chamberTop: -0.25, domeTop: -0.18, mountR: 0.07,
                                pumps: [P(angle: .pi / 2, dist: 0.13, top: -0.04, length: 0.16, radius: 0.045, kind: .electric),
                                        P(angle: -.pi / 2, dist: 0.13, top: -0.04, length: 0.16, radius: 0.045, kind: .electric)],
                                preburner: false, gasGenerator: false, exhaust: .none, regenEnd: 0.12, extStart: 0.12, flutes: 0,
                                bands: [0.6], manifoldT: 0, bellMat: printed, extMat: niobium)
        default:
            return nil
        }
    }

    // MARK: geometry helpers

    /// Bell radius at fraction t (0 throat … 1 exit): the same contour CraftMesh's bells use.
    static func bellR(_ d: EngineDesign, _ t: Float) -> Float { StackMesh.rvacBellRadius(t, throat: d.rt, exit: d.re) }
    static func bellY(_ d: EngineDesign, _ t: Float) -> Float { d.throatY - t * (d.H + d.throatY) }
    /// Point at radius r, angle a (0 = +Z, lathe convention), height y.
    static func at(_ r: Float, _ a: Float, _ y: Float) -> Vec3 { Vec3(r * sinf(a), y, r * cosf(a)) }
    static func ring(_ major: Float, _ minor: Float, _ y: Float, segs: Int = 48) -> (MeshData, float4x4) {
        (MeshBuilder.torus(major: major, minor: minor, majorSegments: segs, minorSegments: 8), float4x4(translation: Vec3(0, y, 0)))
    }
    static func cyl(_ r: Float, _ y0: Float, _ y1: Float, at c: Vec3, segs: Int = 24) -> (MeshData, float4x4) {
        (MeshBuilder.cylinder(radius: r, height: abs(y0 - y1), segments: segs), float4x4(translation: Vec3(c.x, (y0 + y1) / 2, c.z)))
    }

    /// Surface of revolution with `flutes` tubes around it (tube-wall regenerative nozzle).
    static func fluted(_ prof: [SIMD2<Float>], flutes n: Int, segments: Int, heat: (Float) -> Float) -> MeshData {
        var m = MeshData()
        let rows = prof.count
        guard rows >= 2, n > 0 else { return m }
        let S = segments + 1
        var pos = [Vec3](repeating: .zero, count: rows * S)
        var ao = [Float](repeating: 1, count: rows * S)
        for i in 0..<rows {
            let r = prof[i].x, y = prof[i].y
            let tubeR = Float.pi * r / Float(n)
            for j in 0...segments {
                let a = Float(j) / Float(segments) * 2 * .pi
                let bump = sqrtf(abs(cosf(Float(n) * a / 2)))
                let rr = r + tubeR * 0.9 * (bump - 1)
                pos[i * S + j] = Vec3(rr * sinf(a), y, rr * cosf(a))
                ao[i * S + j] = 0.55 + 0.45 * bump
            }
        }
        for i in 0..<rows {
            for j in 0...segments {
                let jp = j == segments ? 1 : j + 1, jm = j == 0 ? segments - 1 : j - 1
                let ip = min(i + 1, rows - 1), im = max(i - 1, 0)
                let du = pos[i * S + jp] - pos[i * S + jm]
                let dv = pos[ip * S + j] - pos[im * S + j]
                var nn = simd_normalize(simd_cross(dv, du))
                let radial = Vec3(pos[i * S + j].x, 0, pos[i * S + j].z)
                if simd_dot(nn, radial) < 0 { nn = -nn }
                let t = Float(j) / Float(segments)
                m.vertices.append(Vertex(position: Vec4(pos[i * S + j], ao[i * S + j]), normal: Vec4(nn, 0),
                                         uv: Vec4(t * 2 * .pi * prof[i].x, prof[i].y, heat(prof[i].y), 0)))
            }
        }
        for i in 0..<(rows - 1) {
            for j in 0..<segments {
                let a = UInt32(i * S + j), b = a + 1, c = UInt32((i + 1) * S + j), dd = c + 1
                m.indices += [a, c, b, b, c, dd]
            }
        }
        return m
    }

    // MARK: build

    static func build(_ d: EngineDesign) -> [MeshPart] {
        var block = MeshData(), head = MeshData(), pumps = MeshData(), ducts = MeshData(), coated = MeshData()
        var bell = MeshData(), ext = MeshData(), liner = MeshData()
        let k = d.k
        let H = d.H, span = max(H + d.throatY, 0.1)
        let heatFn: (Float) -> Float = { y in 0.5 + 0.5 * clampf((y + H) / span, 0, 1) }
        let segs = max(40, min(96, Int(d.re * 60)))

        // gimbal block + thrust ball
        let mr = d.mountR
        block.append(MeshBuilder.lathe([SIMD2(0, 0), SIMD2(mr, 0), SIMD2(mr, -0.05 * k), SIMD2(mr * 0.55, -0.1 * k),
                                        SIMD2(mr * 0.45, -0.2 * k), SIMD2(mr * 0.8, -0.26 * k), SIMD2(mr * 0.8, -0.3 * k),
                                        SIMD2(0, -0.3 * k)], segments: 40, creaseDegrees: 30))
        // thrust frame struts: block → dome (4 legs)
        for i in 0..<4 {
            let a = Float(i) * .pi / 2 + .pi / 4
            block.append(MeshBuilder.beam(from: at(mr * 0.7, a, -0.28 * k), to: at(d.rc * 0.85, a, d.domeTop + 0.02 * k), width: 0.06 * k))
        }

        // injector dome, chamber, convergent section → throat
        let chamberBottom = d.throatY + (d.rc - d.rt) * 1.3
        var hp: [SIMD2<Float>] = [SIMD2(0, d.domeTop + 0.05 * k), SIMD2(d.rc * 0.45, d.domeTop), SIMD2(d.rc * 0.85, d.domeTop - (d.domeTop - d.chamberTop) * 0.35),
                                  SIMD2(d.rc * 1.08, d.chamberTop), SIMD2(d.rc * 1.08, d.chamberTop - 0.04 * k), SIMD2(d.rc, d.chamberTop - 0.05 * k)]
        hp.append(SIMD2(d.rc, chamberBottom))
        for i in 1...8 {
            let t = Float(i) / 8
            let s = 0.5 - 0.5 * cosf(t * .pi)
            hp.append(SIMD2(d.rc + (d.rt + 0.012 * k - d.rc) * s, chamberBottom + (d.throatY - chamberBottom) * t))
        }
        head.append(MeshBuilder.lathe(hp, segments: 48, creaseDegrees: 35))
        // injector flange bolts ring + chamber collar
        let (fr, ft) = ring(d.rc * 1.1, 0.03 * k, d.chamberTop - 0.02 * k)
        ducts.append(fr, transform: ft)
        let (cr, ct) = ring(d.rc + 0.03 * k, 0.035 * k, chamberBottom + 0.05 * k)
        ducts.append(cr, transform: ct)
        for i in 0..<16 {
            let a = Float(i) / 16 * 2 * .pi
            block.append(MeshBuilder.bolt(radius: 0.018 * k, height: 0.03 * k),
                         transform: float4x4(translation: at(d.rc * 1.04, a, d.chamberTop + 0.01 * k)))
        }

        // bell (regen + extension) and liner
        let n = 30
        var outerRegen: [SIMD2<Float>] = [], outerExt: [SIMD2<Float>] = [], inner: [SIMD2<Float>] = []
        let split = min(max(d.extStart, 0), 1)
        for i in 0...n {
            let t = Float(i) / Float(n)
            let p = SIMD2(bellR(d, t) + 0.012 * k, bellY(d, t))
            if t <= split + 1e-4 { outerRegen.append(p) }
            if t >= split - 1e-4 { outerExt.append(p) }
        }
        if split > 0.001 && split < 0.999 { outerExt.insert(SIMD2(bellR(d, split) + 0.012 * k, bellY(d, split)), at: 0) }
        if outerExt.count >= 2 { outerExt.append(SIMD2(d.re - 0.01 * k, -H)) } else { outerRegen.append(SIMD2(d.re - 0.01 * k, -H)) }
        if d.flutes > 0 && outerRegen.count >= 2 {
            bell.append(fluted(outerRegen, flutes: d.flutes, segments: d.flutes * 4, heat: heatFn))
        } else if outerRegen.count >= 2 {
            bell.append(MeshBuilder.lathe(outerRegen, segments: segs, creaseDegrees: 40, heat: heatFn, detail: 2))
        }
        if outerExt.count >= 2 { ext.append(MeshBuilder.lathe(outerExt, segments: segs, creaseDegrees: 40, heat: heatFn, detail: 2)) }
        for i in stride(from: n, through: 0, by: -1) {
            let t = Float(i) / Float(n)
            inner.append(SIMD2(bellR(d, t), bellY(d, t)))
        }
        inner.append(SIMD2(0, d.throatY + 0.2 * k))
        liner.append(MeshBuilder.lathe(inner, segments: segs, creaseDegrees: 40, heat: heatFn,
                                       aoFn: { _, y in 0.35 + 0.65 * clampf((d.throatY - 0.1 - y) / max(span * 0.6, 0.1), 0, 1) }))
        // exit lip, hat bands, regen inlet manifold
        let (lr, lt) = ring(d.re, 0.018 * k + 0.004, -H, segs: segs)
        ducts.append(lr, transform: lt)
        for t in d.bands {
            let (br, bt) = ring(bellR(d, t) + 0.02 * k, 0.025 * k, bellY(d, t), segs: segs)
            ducts.append(br, transform: bt)
        }
        if d.regenEnd > 0.02 {
            let t = min(d.regenEnd, 0.98)
            let (mr2, mt) = ring(bellR(d, t) + 0.05 * k, 0.055 * k, bellY(d, t), segs: segs)
            ducts.append(mr2, transform: mt)
        }

        // turbopumps
        for (idx, p) in d.pumps.enumerated() {
            let c = at(p.dist, p.angle, 0)
            let yb = p.top - p.length
            switch p.kind {
            case .turbo:
                let (hm, ht) = cyl(p.radius, p.top, yb + p.length * 0.25, at: c)
                pumps.append(hm, transform: ht)
                // volute and turbine
                var vol = MeshBuilder.torus(major: p.radius * 1.02, minor: p.radius * 0.38, majorSegments: 32, minorSegments: 10)
                vol.setAO { _, _ in 0.85 }
                pumps.append(vol, transform: float4x4(translation: Vec3(c.x, p.top - p.length * 0.35, c.z)))
                let (tm, tt) = cyl(p.radius * 1.12, yb + p.length * 0.25, yb, at: c)
                pumps.append(tm, transform: tt)
                let (ir, it) = ring(p.radius * 0.7, 0.03 * k, p.top + 0.01 * k, segs: 24)
                ducts.append(ir, transform: float4x4(translation: Vec3(c.x, 0, c.z)) * it)
                // inlet duct from the mount (propellant feed through the gimbal)
                ducts.append(MeshBuilder.tube(points: [at(mr * 0.9, p.angle + 0.5, -0.02 * k), at(mr * 1.6, p.angle + 0.3, -0.06 * k),
                                                       Vec3(c.x, p.top + 0.12 * k, c.z)], radius: p.radius * 0.42, radialSegments: 14))
                // discharge duct to the injector dome, with a main valve
                let mid = at((p.dist + d.rc) * 0.55, p.angle + 0.35, (p.top - p.length * 0.35 + d.chamberTop) / 2)
                let vol0 = at(p.dist + p.radius * 1.2, p.angle + 0.15, p.top - p.length * 0.35)
                let inj = at(d.rc * 1.05, p.angle + 0.25, d.chamberTop + 0.04 * k)
                ducts.append(MeshBuilder.tube(points: [vol0, mid, inj], radius: p.radius * 0.32, radialSegments: 14))
                coated.append(MeshBuilder.cylinder(radius: p.radius * 0.5, height: p.radius * 0.9, segments: 16),
                              transform: float4x4(translation: mid))
                coated.append(MeshBuilder.box(size: Vec3(p.radius * 0.5, p.radius * 0.4, p.radius * 0.6)),
                              transform: float4x4(translation: mid + Vec3(0, p.radius * 0.6, 0)))
                // preburner / gas generator under the turbine
                if d.preburner || (d.gasGenerator && idx == 0) {
                    let pr = p.radius * 0.62
                    let (gm, gt) = cyl(pr, yb, yb - p.length * 0.32, at: c)
                    pumps.append(gm, transform: gt)
                    var dome = MeshBuilder.lathe([SIMD2(pr, 0), SIMD2(pr * 0.8, -pr * 0.45), SIMD2(0, -pr * 0.6)], segments: 20)
                    dome.setAO { _, _ in 0.9 }
                    pumps.append(dome, transform: float4x4(translation: Vec3(c.x, yb - p.length * 0.32, c.z)))
                    // hot-gas / igniter line and propellant feed
                    coated.append(MeshBuilder.tube(points: [Vec3(c.x, yb - p.length * 0.2, c.z) + at(pr, p.angle - 1.2, 0),
                                                            at(d.rc * 1.1, p.angle - 0.6, d.chamberTop - 0.1 * k)], radius: 0.025 * k, radialSegments: 8))
                }
                // regen coolant line: pump → regen inlet manifold
                if d.regenEnd > 0.02 && idx == 0 {
                    let t = min(d.regenEnd, 0.98)
                    ducts.append(MeshBuilder.tube(points: [Vec3(c.x, yb + p.length * 0.2, c.z) + at(p.radius, p.angle - 0.4, 0),
                                                           at(max(p.dist * 0.8, bellR(d, t * 0.5) + 0.2 * k), p.angle - 0.45, (yb + bellY(d, t)) / 2),
                                                           at(bellR(d, t) + 0.07 * k, p.angle - 0.5, bellY(d, t) + 0.04 * k)],
                                                  radius: p.radius * 0.28, radialSegments: 12))
                }
            case .electric:
                // pump on top, electric motor can below, power cable
                let (hm, ht) = cyl(p.radius, p.top, p.top - p.length * 0.45, at: c, segs: 16)
                pumps.append(hm, transform: ht)
                let (mm, mt) = cyl(p.radius * 1.05, p.top - p.length * 0.45, yb, at: c, segs: 16)
                coated.append(mm, transform: mt)
                for f in [Float(0.2), 0.45, 0.7] {
                    let (fr2, ft2) = ring(p.radius * 1.07, 0.006, p.top - p.length * (0.45 + f * 0.55), segs: 16)
                    ducts.append(fr2, transform: float4x4(translation: Vec3(c.x, 0, c.z)) * ft2)
                }
                ducts.append(MeshBuilder.tube(points: [Vec3(c.x, p.top - p.length * 0.25, c.z), at(d.rc * 1.6, p.angle + 0.3, (p.top + d.chamberTop) / 2),
                                                       at(d.rc * 1.05, p.angle + 0.2, d.chamberTop + 0.01)], radius: p.radius * 0.28, radialSegments: 10))
                coated.append(MeshBuilder.tube(points: [Vec3(c.x, yb, c.z), at(p.dist * 1.2, p.angle - 0.4, yb + 0.05), at(mr * 1.3, p.angle - 0.8, -0.01)],
                                               radius: 0.008, radialSegments: 6))
            }
        }

        // turbine exhaust
        if let p = d.pumps.first {
            let c = at(p.dist, p.angle, 0)
            let yb = p.top - p.length
            switch d.exhaust {
            case .duct:
                let t1: Float = 0.55, t2: Float = 0.8
                coated.append(MeshBuilder.tube(points: [Vec3(c.x, yb + p.length * 0.1, c.z) + at(p.radius * 1.1, p.angle + 0.6, 0),
                                                        at(p.dist * 1.05, p.angle + 0.3, d.throatY),
                                                        at(bellR(d, t1) + 0.25 * k, p.angle + 0.25, bellY(d, t1)),
                                                        at(bellR(d, t2) + 0.22 * k, p.angle + 0.22, bellY(d, t2))],
                                               radius: 0.13 * k, radialSegments: 16, capEnds: false))
            case .manifold:
                let t = d.manifoldT
                let (mr3, mt3) = ring(bellR(d, t) + 0.14 * k, 0.12 * k, bellY(d, t), segs: segs)
                pumps.append(mr3, transform: mt3)
                ducts.append(MeshBuilder.tube(points: [Vec3(c.x, yb, c.z), at(p.dist * 0.95, p.angle + 0.15, (yb + bellY(d, t)) / 2),
                                                       at(bellR(d, t) + 0.2 * k, p.angle + 0.1, bellY(d, t) + 0.12 * k)],
                                              radius: 0.16 * k, radialSegments: 16))
                // heat-exchanger box on the turbine exhaust
                coated.append(MeshBuilder.box(size: Vec3(0.3, 0.35, 0.3) * k), transform: float4x4(translation: Vec3(c.x, yb - 0.15 * k, c.z) * 0.92))
            case .tapOff:
                ducts.append(MeshBuilder.tube(points: [at(d.rc * 1.02, p.angle - 0.3, chamberBottom + 0.05 * k),
                                                       at((d.rc + p.dist) * 0.5, p.angle - 0.2, (chamberBottom + yb) / 2),
                                                       Vec3(c.x, yb + 0.02, c.z)], radius: 0.04 * k, radialSegments: 10))
                coated.append(MeshBuilder.tube(points: [Vec3(c.x, yb, c.z), at(p.dist * 1.05, p.angle + 0.4, d.throatY + 0.1 * k),
                                                        at(bellR(d, 0.2) + 0.1 * k, p.angle + 0.5, bellY(d, 0.2))],
                                               radius: 0.07 * k, radialSegments: 12, capEnds: false))
            case .none:
                break
            }
        }

        // TVC actuators (two, 90° apart): body + rod + clevis ends
        for a in [Float(0), .pi] {
            let top = at(mr * 2.1, a, -0.04 * k), bot = at(d.rc + 0.06 * k, a, d.chamberTop - 0.06 * k)
            let mid = top + (bot - top) * 0.55
            coated.append(MeshBuilder.tube(points: [top, mid], radius: 0.055 * k, radialSegments: 12))
            block.append(MeshBuilder.tube(points: [mid, bot], radius: 0.028 * k, radialSegments: 10))
            for e in [top, bot] {
                block.append(MeshBuilder.box(size: Vec3(0.07, 0.07, 0.07) * k), transform: float4x4(translation: e))
            }
            // hydraulic / electric line to each actuator
            coated.append(MeshBuilder.tube(points: [top + Vec3(0, 0.02 * k, 0), at(mr * 1.3, a + 0.3, -0.02 * k)], radius: 0.012 * k, radialSegments: 6))
        }
        // engine controller box + harness to the injector
        let ca: Float = .pi * 0.25
        let ctl = at(d.rc * 1.25 + 0.12 * k, ca, (d.domeTop + d.chamberTop) / 2)
        coated.append(MeshBuilder.box(size: Vec3(0.26, 0.2, 0.1) * k), transform: float4x4(translation: ctl) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: ca))
        coated.append(MeshBuilder.tube(points: [ctl, at(d.rc * 1.1, ca + 0.3, d.chamberTop - 0.02 * k), at(d.rc + 0.02 * k, ca + 0.5, chamberBottom)],
                                       radius: 0.014 * k, radialSegments: 6))
        coated.append(MeshBuilder.tube(points: [ctl, at(mr * 1.2, ca - 0.2, -0.05 * k)], radius: 0.016 * k, radialSegments: 6))

        var parts = [
            MeshPart(name: "block", data: block, material: .polishedSteel),
            MeshPart(name: "head", data: head, material: .darkSteel),
            MeshPart(name: "pumps", data: pumps, material: .inconel),
            MeshPart(name: "ducts", data: ducts, material: .brushedSteel),
            MeshPart(name: "coated", data: coated, material: .coatedBlack),
            MeshPart(name: "bell", data: bell, material: d.bellMat),
            MeshPart(name: "nozzleInner", data: liner, material: linerMat),
        ]
        if !ext.vertices.isEmpty { parts.append(MeshPart(name: "bellExt", data: ext, material: d.extMat)) }
        return parts.filter { !$0.data.vertices.isEmpty }
    }
}
