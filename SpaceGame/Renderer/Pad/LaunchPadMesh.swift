import simd
import Foundation

/// Pad dimensions for the TSR launch pad (matches the f9_stacked reference: square concrete pad, squat stainless
/// launch mount on four legs, flame opening under it, cryo lines and ground pipes snaking in, equipment boxes and tanks).
/// Pad frame: origin = pad centre at deck level, +Y up. Mirrored by Tools/StackPreview/stack_geom.py.
struct LaunchPadConfig {
    var padHalf: Float = 26.0               // square concrete pad, 52 × 52 m
    var mountHeight: Float = 6.0            // top of the mount = booster heat-shield plane (vehicle origin)
    var mountHalf: Float = 4.7              // square table top
    var mountThickness: Float = 1.0
    var mountHoleRadius: Float = 3.15       // engines pass through the table into the opening
    var legOffset: Float = 4.1              // leg centres at (±legOffset, ±legOffset)
    var legWidth: Float = 1.1
    var openingHalf: Float = 3.4            // square flame opening in the deck under the mount
    var openingDepth: Float = 5.0

    static let standard = LaunchPadConfig()

    /// Where the vehicle frame origin sits in the pad frame.
    var vehicleOrigin: Vec3 { Vec3(0, mountHeight, 0) }
}

/// World placement of the TSR pad at the Texas site: 110 m north (+Z) of the TV-1 pad (TV1Site.padCenter = (−400, 0, 0)),
/// clear of the TV-1 pad, its +X flame trench and its landing zone at z = −300. Kept here, not in Physics, until wired in.
enum LaunchPadSite {
    static let center = DVec3(-400, 0, 110)
}

enum LaunchPadMesh {

    static func build(_ c: LaunchPadConfig = .standard) -> [MeshPart] {
        let H = c.padHalf, oh = c.openingHalf, y: Float = 0.012
        var deck = MeshData(), pit = MeshData(), mount = MeshData(), cryo = MeshData(), pipes = MeshData()
        var hoses = MeshData(), boxes = MeshData(), tanks = MeshData(), rails = MeshData()

        // deck: four slabs around the flame opening, plus a raised kerb around the pad edge
        deck.append(MeshBuilder.plane(minX: -H, maxX: H, minZ: -H, maxZ: -oh, y: y))
        deck.append(MeshBuilder.plane(minX: -H, maxX: H, minZ: oh, maxZ: H, y: y))
        deck.append(MeshBuilder.plane(minX: -H, maxX: -oh, minZ: -oh, maxZ: oh, y: y))
        deck.append(MeshBuilder.plane(minX: oh, maxX: H, minZ: -oh, maxZ: oh, y: y))
        for s in [Float(-1), 1] {
            deck.append(MeshBuilder.box(size: Vec3(2 * H + 0.6, 0.3, 0.3)), transform: float4x4(translation: Vec3(0, 0.15, s * (H + 0.15))))
            deck.append(MeshBuilder.box(size: Vec3(0.3, 0.3, 2 * H)), transform: float4x4(translation: Vec3(s * (H + 0.15), 0.15, 0)))
        }
        // flame opening: four walls, a floor, and a wedge deflector that splits the plume ±X
        let d = c.openingDepth
        pit.append(MeshBuilder.wall(from: SIMD2(-oh, -oh), to: SIMD2(oh, -oh), y0: -d, y1: y, facing: Vec3(0, 0, 1)))
        pit.append(MeshBuilder.wall(from: SIMD2(-oh, oh), to: SIMD2(oh, oh), y0: -d, y1: y, facing: Vec3(0, 0, -1)))
        pit.append(MeshBuilder.wall(from: SIMD2(-oh, -oh), to: SIMD2(-oh, oh), y0: -d, y1: y, facing: Vec3(1, 0, 0)))
        pit.append(MeshBuilder.wall(from: SIMD2(oh, -oh), to: SIMD2(oh, oh), y0: -d, y1: y, facing: Vec3(-1, 0, 0)))
        pit.append(MeshBuilder.plane(minX: -oh, maxX: oh, minZ: -oh, maxZ: oh, y: -d))
        mount.append(deflectorWedge(half: oh, base: -d, peak: -d + 2.2))

        // launch mount: table top with a round engine hole, four legs, cross bracing, hold-down clamps
        let mh = c.mountHeight, mt = c.mountThickness, M = c.mountHalf, R = c.mountHoleRadius
        mount.append(tableTop(half: M, holeRadius: R, y0: mh - mt, y1: mh))
        let lo = c.legOffset, lw = c.legWidth
        for sx in [Float(-1), 1] {
            for sz in [Float(-1), 1] {
                let base = Vec3(sx * lo, 0, sz * lo)
                // tapered leg: wide foot plate, column, flared knee under the table
                mount.append(MeshBuilder.box(size: Vec3(lw * 1.8, 0.35, lw * 1.8)), transform: float4x4(translation: base + Vec3(0, 0.175, 0)))
                mount.append(MeshBuilder.box(size: Vec3(lw, mh - mt, lw)), transform: float4x4(translation: base + Vec3(0, (mh - mt) / 2, 0)))
                mount.append(MeshBuilder.beam(from: base + Vec3(sx * lw * 0.3, 1.0, sz * lw * 0.3),
                                              to: base + Vec3(-sx * 1.6, mh - mt, -sz * 1.6), width: 0.45))
            }
        }
        // horizontal ties between legs at mid height
        for (a, b) in [(Vec3(-lo, 2.4, -lo), Vec3(lo, 2.4, -lo)), (Vec3(-lo, 2.4, lo), Vec3(lo, 2.4, lo)),
                       (Vec3(-lo, 2.4, -lo), Vec3(-lo, 2.4, lo)), (Vec3(lo, 2.4, -lo), Vec3(lo, 2.4, lo))] {
            mount.append(MeshBuilder.beam(from: a, to: b, width: 0.4))
        }
        // eight hold-down clamps around the hole rim
        for i in 0..<8 {
            let a = Float(i) / 8 * 2 * .pi + .pi / 8
            let p = Vec3(sinf(a) * (R + 0.35), mh + 0.3, cosf(a) * (R + 0.35))
            mount.append(MeshBuilder.box(size: Vec3(0.5, 0.6, 0.7)),
                         transform: float4x4(translation: p) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: a))
        }

        // cryo lines (frosted): LOX from −X/−Z, CH4 from −X/+Z, snaking across the deck and up a leg into the mount
        for s in [Float(-1), 1] {
            let z = s * 6.0
            let route: [Vec3] = [Vec3(-H - 1, 0.45, z), Vec3(-17, 0.45, z), Vec3(-13, 0.45, z - s * 1.8), Vec3(-9, 0.45, z - s * 0.6),
                                 Vec3(-6.2, 0.45, s * (lo + 0.8)), Vec3(-lo - 0.9, 0.9, s * (lo - 0.2)), Vec3(-lo - 0.75, 3.4, s * (lo - 0.6)),
                                 Vec3(-M + 0.4, mh - mt - 0.3, s * (lo - 1.2))]
            cryo.append(MeshBuilder.tube(points: route, radius: 0.24, radialSegments: 14, samplesPerSpan: 8))
            // pipe saddles along the deck run
            for x in [Float(-22), -17, -12] {
                pipes.append(MeshBuilder.box(size: Vec3(0.3, 0.32, 0.8)), transform: float4x4(translation: Vec3(x, 0.16, routeZ(route, atX: x))))
            }
        }
        // smaller service pipes and black hoses curling to equipment
        let servicePaths: [[Vec3]] = [
            [Vec3(-H - 1, 0.25, -2.2), Vec3(-16, 0.25, -2.4), Vec3(-10, 0.25, -1.4), Vec3(-6, 0.3, -2.8), Vec3(-lo - 0.6, 0.8, -lo + 0.6)],
            [Vec3(-H - 1, 0.25, 2.0), Vec3(-15, 0.25, 2.6), Vec3(-9, 0.25, 1.6), Vec3(-6, 0.3, 3.0), Vec3(-lo - 0.6, 0.8, lo - 0.6)],
            [Vec3(-H - 1, 0.2, 0.2), Vec3(-14, 0.2, 0.0), Vec3(-8, 0.2, 0.6), Vec3(-lo - 1.1, 0.2, 0.0), Vec3(-M, 1.2, 0.0)],
        ]
        for p in servicePaths { pipes.append(MeshBuilder.tube(points: p, radius: 0.12, radialSegments: 10, samplesPerSpan: 8)) }
        let hosePaths: [[Vec3]] = [
            [Vec3(-14, 0.6, -10.5), Vec3(-12, 0.12, -9.0), Vec3(-9, 0.12, -9.6), Vec3(-6.5, 0.12, -7.2), Vec3(-lo - 0.4, 1.5, -lo - 0.4)],
            [Vec3(-14, 0.6, -10.0), Vec3(-11.5, 0.1, -8.2), Vec3(-8, 0.1, -8.4), Vec3(-6, 0.1, -6.4), Vec3(-lo - 0.2, 2.2, -lo - 0.5)],
            [Vec3(-17.5, 0.5, 10.5), Vec3(-15, 0.1, 9.4), Vec3(-11, 0.1, 10.2), Vec3(-7, 0.1, 7.6), Vec3(-lo - 0.4, 1.8, lo + 0.4)],
            [Vec3(-21, 0.4, -14.5), Vec3(-18, 0.1, -12.0), Vec3(-15.5, 0.1, -11.4)],
        ]
        for p in hosePaths { hoses.append(MeshBuilder.tube(points: p, radius: 0.075, radialSegments: 8, samplesPerSpan: 10)) }

        // equipment boxes (control cabinets, skids) and small tanks
        let boxSpecs: [(Vec3, Vec3)] = [
            (Vec3(-14, 0, -10.5), Vec3(1.6, 1.3, 1.2)), (Vec3(-17.5, 0, 10.5), Vec3(1.4, 1.1, 1.4)), (Vec3(-21, 0, -15), Vec3(2.4, 1.0, 1.4)),
            (Vec3(9, 0, -12), Vec3(1.2, 1.5, 1.0)), (Vec3(12, 0, 14), Vec3(2.0, 1.2, 1.6)), (Vec3(-8, 0, 15), Vec3(1.0, 0.9, 0.8)),
            (Vec3(16, 0, -6), Vec3(1.0, 0.8, 1.0)),
        ]
        for (p, s) in boxSpecs {
            boxes.append(MeshBuilder.box(size: s), transform: float4x4(translation: p + Vec3(0, s.y / 2 + 0.05, 0)))
            boxes.append(MeshBuilder.box(size: Vec3(s.x + 0.2, 0.1, s.z + 0.2)), transform: float4x4(translation: p + Vec3(0, 0.05, 0)))
        }
        for p in [Vec3(-18, 0, -18), Vec3(-16.6, 0, -18), Vec3(14, 0, 18), Vec3(18, 0, 9)] {
            tanks.append(MeshBuilder.lathe([SIMD2(0, 2.3), SIMD2(0.32, 2.22), SIMD2(0.45, 2.0), SIMD2(0.45, 0.25), SIMD2(0.3, 0.0)], segments: 24),
                         transform: float4x4(translation: p))
        }
        // horizontal storage tank on saddles
        let toX = float4x4(rotationAxis: Vec3(0, 0, 1), angle: .pi / 2)
        tanks.append(MeshBuilder.lathe([SIMD2(0, 3.6), SIMD2(0.8, 3.4), SIMD2(1.1, 3.0), SIMD2(1.1, -3.0), SIMD2(0.8, -3.4), SIMD2(0, -3.6)], segments: 32),
                     transform: float4x4(translation: Vec3(17, 1.5, -18)) * toX)
        for dx in [Float(-2), 2] {
            boxes.append(MeshBuilder.box(size: Vec3(0.4, 0.8, 2.0)), transform: float4x4(translation: Vec3(17 + dx, 0.4, -18)))
        }
        // bollards and a short guard rail along the −X edge
        for i in 0..<9 {
            let z = -16 + Float(i) * 4
            rails.append(MeshBuilder.cylinder(radius: 0.08, height: 1.1, segments: 10), transform: float4x4(translation: Vec3(-H + 1.0, 0.55, z)))
        }
        rails.append(MeshBuilder.beam(from: Vec3(-H + 1.0, 1.05, -16), to: Vec3(-H + 1.0, 1.05, 16), width: 0.07))
        rails.append(MeshBuilder.beam(from: Vec3(-H + 1.0, 0.6, -16), to: Vec3(-H + 1.0, 0.6, 16), width: 0.06))
        for p in [Vec3(8, 0, 9), Vec3(-9, 0, -16), Vec3(20, 0, 2)] {
            rails.append(MeshBuilder.cylinder(radius: 0.14, height: 0.9, segments: 12), transform: float4x4(translation: p + Vec3(0, 0.45, 0)))
        }

        let mountSteel = Material(baseColor: Vec3(0.62, 0.61, 0.59), metallic: 1.0, roughness: 0.34, kind: .brushed)
        let frost = Material(baseColor: Vec3(0.84, 0.85, 0.86), metallic: 0.6, roughness: 0.4, kind: .frostedSteel)
        return [
            MeshPart(name: "f9PadDeck", data: deck, material: Material(baseColor: Vec3(0.50, 0.49, 0.46), metallic: 0, roughness: 0.85, kind: .concrete)),
            MeshPart(name: "f9PadOpening", data: pit, material: Material(baseColor: Vec3(0.18, 0.17, 0.16), metallic: 0, roughness: 0.9, kind: .weatheredConcrete)),
            MeshPart(name: "f9PadMount", data: mount, material: mountSteel),
            MeshPart(name: "f9PadCryo", data: cryo, material: frost),
            MeshPart(name: "f9PadPipes", data: pipes, material: Material(baseColor: Vec3(0.45, 0.45, 0.46), metallic: 0.8, roughness: 0.45, kind: .paint)),
            MeshPart(name: "f9PadHoses", data: hoses, material: .blackPlastic),
            MeshPart(name: "f9PadBoxes", data: boxes, material: Material(baseColor: Vec3(0.42, 0.40, 0.36), metallic: 0.3, roughness: 0.6, kind: .paint)),
            MeshPart(name: "f9PadTanks", data: tanks, material: .whitePaint),
            MeshPart(name: "f9PadRails", data: rails, material: .structureGray),
        ]
    }

    /// z of a route polyline at a given x (linear between its points; routes run monotonically in x on the deck).
    static func routeZ(_ route: [Vec3], atX x: Float) -> Float {
        for i in 0..<(route.count - 1) {
            let a = route[i], b = route[i + 1]
            if (a.x - x) * (b.x - x) <= 0, abs(b.x - a.x) > 1e-5 { return a.z + (b.z - a.z) * (x - a.x) / (b.x - a.x) }
        }
        return route[0].z
    }

    /// Square slab (half-size `half`) from y0 to y1 with a round through-hole of `holeRadius`.
    static func tableTop(half: Float, holeRadius: Float, y0: Float, y1: Float) -> MeshData {
        var m = MeshData()
        let seg = 48
        // top and bottom faces: fan between the hole circle and the square outline (each ray meets the square)
        for (yy, up) in [(y1, true), (y0, false)] {
            let n = Vec3(0, up ? 1 : -1, 0)
            for k in 0..<seg {
                let a0 = Float(k) / Float(seg) * 2 * .pi, a1 = Float(k + 1) / Float(seg) * 2 * .pi
                let i0 = Vec3(sinf(a0) * holeRadius, yy, cosf(a0) * holeRadius), i1 = Vec3(sinf(a1) * holeRadius, yy, cosf(a1) * holeRadius)
                let o0 = squareRay(a0, half, yy), o1 = squareRay(a1, half, yy)
                quad(&m, i0, i1, o0, o1, n)
            }
        }
        // outer sides
        for (nx, nz) in [(Float(1), Float(0)), (-1, 0), (0, 1), (0, -1)] {
            let n = Vec3(nx, 0, nz)
            let t = Vec3(nz, 0, -nx)
            let c = n * half
            quad(&m, c - t * half + Vec3(0, y0, 0), c + t * half + Vec3(0, y0, 0), c - t * half + Vec3(0, y1, 0), c + t * half + Vec3(0, y1, 0), n)
        }
        // hole wall, facing the axis
        m.append(MeshBuilder.lathe([SIMD2(holeRadius, y0), SIMD2(holeRadius, y1)], segments: seg))
        return m
    }

    /// Point where the ray at angle a (x = sin, z = cos) meets the square of half-size h.
    static func squareRay(_ a: Float, _ h: Float, _ y: Float) -> Vec3 {
        let dx = sinf(a), dz = cosf(a)
        let s = h / max(abs(dx), abs(dz))
        return Vec3(dx * s, y, dz * s)
    }

    /// Ridge running along Z in the opening floor, sloping down to ±X.
    static func deflectorWedge(half: Float, base: Float, peak: Float) -> MeshData {
        var m = MeshData()
        for sx in [Float(-1), 1] {
            let a = Vec3(0, peak, -half), b = Vec3(0, peak, half)
            let c = Vec3(sx * half, base + 0.2, -half), d = Vec3(sx * half, base + 0.2, half)
            let n = simd_normalize(Vec3(sx * (peak - base), half, 0))
            quad(&m, a, b, c, d, n)
        }
        return m
    }

    /// Quad p0-p1 / p2-p3 (p0,p1 one edge, p2,p3 the opposite edge in the same order), wound to face `n`.
    static func quad(_ m: inout MeshData, _ p0: Vec3, _ p1: Vec3, _ p2: Vec3, _ p3: Vec3, _ n: Vec3) {
        let base = UInt32(m.vertices.count)
        for p in [p0, p1, p2, p3] {
            m.vertices.append(Vertex(position: Vec4(p, 1), normal: Vec4(n, 0), uv: Vec4(p.x + p.y * 0.3, p.z + p.y * 0.3, 0, 0)))
        }
        let geo = simd_cross(p1 - p0, p2 - p0)
        m.indices += simd_dot(geo, n) > 0 ? [base, base + 1, base + 2, base + 2, base + 1, base + 3]
                                          : [base, base + 2, base + 1, base + 1, base + 2, base + 3]
    }
}
