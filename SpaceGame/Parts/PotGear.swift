// PotGear.swift — Pot's EVA gear, modelled on a NASA spacesuit but kept round and friendly: a hard helmet shell over
// the bubble (like the shuttle / ISS suit's visor assembly) with EVA lights on its sides and a gold sun visor that
// slides down over his face and back up under the shell, a thick sealed neck ring joining the bubble to the suit, a
// life-support backpack (PLSS) sitting on the jetpack behind his helmet, the blue and red cooling / oxygen hoses
// running from it round his waist to the chest control unit, a bigger display-and-control unit on his chest, and two
// floodlights on his shoulder straps that light the ground at night (a real spot light: GameEngine+Explore).
// All parts are rigid, in Pot's body frame (x right, y up, z forward, feet at the origin) unless noted; Engine/Pot.swift
// poses them. The hose route and the lamp mounts were measured against the sculpted suit (pot_suit.bin, torso
// surface + 2 cm) and checked against the arm swing, so the arms never pass through them.
// Depends on: MeshBuilder, Mesh (MeshData, Material), PotMesh materials. simd only.

import simd
import Foundation

enum PotGear {
    // ---- helmet (helmet frame: origin at the bubble centre, body (0, 1.17, 0.02)) ----
    static let helmetCentre = Vec3(0, 1.17, 0.02)
    static let shellR: Float = 0.293, shellInner: Float = 0.284
    static let visorR: Float = 0.2775               // between the bubble (0.27) and the shell (0.284): it slides under the shell
    static let visorHalf: Float = 0.95              // angular radius of the visor (rad)
    static let faceDir = simd_normalize(Vec3(0, -0.15, 0.99))
    static let faceOpen: Float = 1.25               // the shell's face opening (angle from faceDir, rad)
    static let shellLowestY: Float = -0.55          // the shell's bottom edge (direction y): just above the neck ring
    /// Visor angles (rotation about the helmet's x axis): lowered over the face (its lower edge just above the neck
    /// ring), raised up under the shell.
    static let visorDownAngle: Float = -0.36, visorUpAngle: Float = -1.35
    /// Where his hands hold the visor: its lower edge either side of the pull tab (azimuth from the bottom, rad). The
    /// IK target is his wrist, `wristOut` m out from the visor along the radius, so the mitten's fingers reach the
    /// grip. His short arms reach it from the lowered position up to `reachAngle`; past that the visor slides on by
    /// itself. (Checked against the sculpted sleeves, 7.3 / 6.3 cm radius, the shell, the neck ring and the torso:
    /// clear all the way, elbows out to the sides and a little down.)
    static let gripPhi: Float = 0.5, wristOut: Float = 0.15, reachAngle: Float = -0.6
    static let elbowPole = Vec3(1, -0.8, 0)

    /// The wrist target in Pot's body frame for the visor at `angle`, `side` −1 left / +1 right.
    static func visorGrip(angle: Float, side: Float, lift: Float = 0) -> Vec3 {
        let s = sinf(visorHalf)
        let dir = Vec3(side * s * sinf(gripPhi), -s * cosf(gripPhi), cosf(visorHalf))
        let loc = dir * (visorR + 0.006 + wristOut)
        let c = cosf(angle), sn = sinf(angle)
        let r = Vec3(loc.x, loc.y * c - loc.z * sn, loc.y * sn + loc.z * c)
        return helmetCentre + Vec3(0, lift, 0) + r
    }

    // ---- floodlights on the shoulder straps (body frame), aimed forward and down ----
    static let floodMounts: [Vec3] = [Vec3(-0.135, 0.90, 0.175), Vec3(0.135, 0.90, 0.175)]
    static let floodDown: Float = 0.28              // aim pitched down (rad)

    // ---- hoses: right side (red, oxygen), mirrored for the left (blue, cooling water) ----
    static let hoseRight: [Vec3] = [Vec3(0.15, 0.99, -0.40), Vec3(0.13, 0.86, -0.278), Vec3(0.158, 0.74, -0.274),
                                    Vec3(0.239, 0.66, -0.20), Vec3(0.273, 0.615, -0.073), Vec3(0.256, 0.60, 0.045),
                                    Vec3(0.199, 0.62, 0.156), Vec3(0.131, 0.675, 0.201), Vec3(0.084, 0.725, 0.208)]
    static let hoseRadius: Float = 0.0115

    // MARK: builders

    /// Flip any triangle whose winding disagrees with its vertices' normals (counter-clockwise = front, as
    /// MeshBuilder: cross(b − a, c − a) along the normal), for triangles from index `start` on.
    static func orient(_ m: inout MeshData, from start: Int = 0) {
        var i = start
        while i + 2 < m.indices.count {
            let a = m.vertices[Int(m.indices[i])], b = m.vertices[Int(m.indices[i + 1])], c = m.vertices[Int(m.indices[i + 2])]
            let pa = Vec3(a.position.x, a.position.y, a.position.z)
            let pb = Vec3(b.position.x, b.position.y, b.position.z)
            let pc = Vec3(c.position.x, c.position.y, c.position.z)
            let n = Vec3(a.normal.x + b.normal.x + c.normal.x, a.normal.y + b.normal.y + c.normal.y, a.normal.z + b.normal.z + c.normal.z)
            if simd_dot(simd_cross(pb - pa, pc - pa), n) < 0 { m.indices.swapAt(i + 1, i + 2) }
            i += 3
        }
    }

    /// A sphere-patch grid: `dir(u, v)` unit directions for u, v in 0…1, at radius r, normals outward (or inward).
    private static func spherePatch(_ m: inout MeshData, cols: Int, rows: Int, radius r: Float, inward: Bool,
                                    dir: (Float, Float) -> Vec3) {
        let base = UInt32(m.vertices.count)
        for i in 0...rows {
            for j in 0...cols {
                let d = dir(Float(j) / Float(cols), Float(i) / Float(rows))
                m.vertices.append(Vertex(position: Vec4(d * r, 1), normal: Vec4(inward ? -d : d, 0), uv: Vec4(d * r, 0)))
            }
        }
        let w = UInt32(cols + 1)
        let start = m.indices.count
        for i in 0..<rows {
            for j in 0..<cols {
                let a = base + UInt32(i) * w + UInt32(j)
                m.indices += [a, a + 1, a + w, a + w, a + 1, a + w + 1]
            }
        }
        orient(&m, from: start)
    }

    private static func sph(_ th: Float, _ ph: Float) -> Vec3 { Vec3(sinf(th) * sinf(ph), cosf(th), sinf(th) * cosf(ph)) }

    /// The hard helmet shell (helmet frame): a thick spherical shell over the top, back and sides, open at the face
    /// (a wide opening round faceDir) and stopping just above the neck ring, with a rolled rim; EVA light housings
    /// on both sides.
    static func helmetShell() -> MeshData {
        var m = MeshData()
        let seg = 72, rings = 20
        let thBottom = acosf(shellLowestY)
        let cosOpen = cosf(faceOpen)
        // per azimuth (ph from the front, +z): how far down from the crown the shell reaches
        var thMax: [Float] = []
        for j in 0...seg {
            let ph = Float(j) / Float(seg) * 2 * .pi
            var t = thBottom
            let steps = 240
            for k in 1...steps {
                let th = thBottom * Float(k) / Float(steps)
                if simd_dot(sph(th, ph), faceDir) > cosOpen { t = thBottom * Float(k - 1) / Float(steps); break }
            }
            thMax.append(max(t, 0.05))
        }
        func edge(_ u: Float) -> Float {
            let x = u * Float(seg)
            let j = min(Int(x), seg - 1)
            let f = x - Float(j)
            return thMax[j] * (1 - f) + thMax[j + 1] * f
        }
        let dirFn: (Float, Float) -> Vec3 = { u, v in PotGear.sph(edge(u) * v, u * 2 * .pi) }
        spherePatch(&m, cols: seg, rows: rings, radius: shellR, inward: false, dir: dirFn)
        spherePatch(&m, cols: seg, rows: rings, radius: shellInner, inward: true, dir: dirFn)
        // rolled rim joining the outer and inner edges (a half-round lip)
        let base = UInt32(m.vertices.count)
        let lip = 6
        for j in 0...seg {
            let u = Float(j) / Float(seg)
            let th = edge(u), ph = u * 2 * .pi
            let d = sph(th, ph)
            let down = Vec3(cosf(th) * sinf(ph), -sinf(th), cosf(th) * cosf(ph))     // along the meridian, away from the crown
            let mid = (shellR + shellInner) * 0.5, hr = (shellR - shellInner) * 0.5
            for k in 0...lip {
                let a = Float(k) / Float(lip) * .pi
                let n = d * cosf(a) + down * sinf(a)
                let p = d * mid + n * hr
                m.vertices.append(Vertex(position: Vec4(p, 1), normal: Vec4(n, 0), uv: Vec4(p, 0)))
            }
        }
        let start = m.indices.count
        let w = UInt32(lip + 1)
        for j in 0..<seg {
            for k in 0..<lip {
                let a = base + UInt32(j) * w + UInt32(k)
                m.indices += [a, a + 1, a + w, a + w, a + 1, a + w + 1]
            }
        }
        orient(&m, from: start)
        // EVA light housings on both sides of the shell (lenses: helmetLens)
        for side in [Float(-1), 1] {
            var hs = MeshData()
            hs.append(MeshBuilder.box(size: Vec3(0.05, 0.045, 0.085)))
            hs.append(MeshBuilder.cylinder(radius: 0.022, height: 0.02, segments: 20), transform:
                        float4x4(translation: Vec3(0, 0, 0.045)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
            m.append(hs, transform: lightHousing(side))
        }
        return m
    }

    /// The EVA light on the helmet shell's `side`: housing transform (helmet frame).
    static func lightHousing(_ side: Float) -> float4x4 {
        float4x4(translation: Vec3(side * 0.302, 0.03, 0.04)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: side * 0.12)
    }

    /// The EVA lights' glowing lenses (drawn when his lights are on).
    static func helmetLens() -> MeshData {
        var m = MeshData()
        for side in [Float(-1), 1] {
            m.append(PotMesh.ellipsoid(Vec3(0.019, 0.019, 0.006), rings: 8, segments: 18),
                     transform: lightHousing(side) * float4x4(translation: Vec3(0, 0, 0.056)))
        }
        return m
    }

    /// Gold sun visor (helmet frame, pole along +z, posed by a rotation about x): a spherical cap with a rolled
    /// edge, a pull tab at the bottom and the two grip tabs his gloves hold.
    static func visor() -> MeshData {
        var m = MeshData()
        let cap = PotMesh.cap(radius: visorR, maxAngle: visorHalf, rings: 14, segments: 56)
        m.append(cap, transform: float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
        let s = sinf(visorHalf), c = cosf(visorHalf)
        for (phi, size) in [(Float(0), Vec3(0.05, 0.016, 0.012)), (gripPhi, Vec3(0.03, 0.022, 0.014)), (-gripPhi, Vec3(0.03, 0.022, 0.014))] {
            let d = Vec3(s * sinf(phi), -s * cosf(phi), c)
            let p = d * (visorR + 0.006)
            // the tab lies on the visor surface: x along the edge, z out of the surface
            let tz = d, tx = simd_normalize(simd_cross(Vec3(0, 0, 1), d) + Vec3(1e-4, 0, 0))
            let ty = simd_cross(tz, tx)
            let rot = float4x4(columns: (Vec4(tx, 0), Vec4(ty, 0), Vec4(tz, 0), Vec4(p, 1)))
            m.append(MeshBuilder.box(size: size), transform: rot)
        }
        return m
    }

    /// The sealed neck ring (collar frame: body (0, 0.99, 0)): a thick aluminium bearing ring that seats on the suit's
    /// collar and holds the bubble's base, with a locking lip.
    static func neckRing() -> MeshData {
        let prof: [SIMD2<Float>] = [SIMD2(0.196, 0.022), SIMD2(0.206, 0.022), SIMD2(0.214, 0.014), SIMD2(0.216, 0.004),
                                    SIMD2(0.226, 0.0), SIMD2(0.229, -0.008), SIMD2(0.229, -0.026), SIMD2(0.224, -0.034),
                                    SIMD2(0.21, -0.044), SIMD2(0.19, -0.048), SIMD2(0.182, -0.048),
                                    SIMD2(0.182, 0.004), SIMD2(0.196, 0.022)]
        var m = MeshBuilder.lathe(prof, segments: 64, creaseDegrees: 35)
        // locking latches round the ring
        for k in 0..<4 {
            let a = Float(k) / 4 * 2 * .pi + .pi / 4
            m.append(MeshBuilder.box(size: Vec3(0.03, 0.022, 0.016)),
                     transform: float4x4(rotationAxis: Vec3(0, 1, 0), angle: a) * float4x4(translation: Vec3(0, -0.016, 0.232)))
        }
        return m
    }

    /// Life-support backpack (body frame) sitting on the jetpack's top behind the helmet: a rounded white case.
    static func plss() -> MeshData {
        var m = MeshData()
        let c = Vec3(0, 1.115, -0.37)
        let sz = Vec3(0.36, 0.23, 0.15)
        m.append(MeshBuilder.box(size: sz - Vec3(0.04, 0, 0.04)), transform: float4x4(translation: c))
        m.append(MeshBuilder.box(size: sz - Vec3(0, 0.04, 0.04)), transform: float4x4(translation: c))
        m.append(MeshBuilder.box(size: sz - Vec3(0.04, 0.04, 0)), transform: float4x4(translation: c))
        // rounded edges: cylinders along the four vertical and four horizontal edges
        let h = (sz - Vec3(repeating: 0.04)) * 0.5
        for sx in [Float(-1), 1] { for sz2 in [Float(-1), 1] {
            m.append(MeshBuilder.cylinder(radius: 0.02, height: sz.y - 0.04, segments: 12),
                     transform: float4x4(translation: c + Vec3(sx * h.x, 0, sz2 * h.z)))
        } }
        for sy in [Float(-1), 1] { for sz2 in [Float(-1), 1] {
            m.append(MeshBuilder.cylinder(radius: 0.02, height: sz.x - 0.04, segments: 12),
                     transform: float4x4(translation: c + Vec3(0, sy * h.y, sz2 * h.z)) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: .pi / 2))
        } }
        for sx in [Float(-1), 1] { for sy in [Float(-1), 1] {
            m.append(MeshBuilder.cylinder(radius: 0.02, height: sz.z - 0.04, segments: 12),
                     transform: float4x4(translation: c + Vec3(sx * h.x, sy * h.y, 0)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
            m.append(PotMesh.ellipsoid(Vec3(repeating: 0.02), at: c + Vec3(sx * h.x, sy * h.y, -h.z), rings: 6, segments: 10))
            m.append(PotMesh.ellipsoid(Vec3(repeating: 0.02), at: c + Vec3(sx * h.x, sy * h.y, h.z), rings: 6, segments: 10))
        } }
        // hose ports on its sides
        for sx in [Float(-1), 1] {
            m.append(MeshBuilder.cylinder(radius: 0.02, height: 0.03, segments: 16),
                     transform: float4x4(translation: Vec3(sx * 0.15, 1.0, -0.40)))
        }
        return m
    }

    /// PLSS details in dark grey: the cover's access panel and vents, the radio antenna stub, the oxygen purge knob.
    static func plssDetail() -> MeshData {
        var m = MeshData()
        let back: Float = -0.37 - 0.075
        m.append(MeshBuilder.box(size: Vec3(0.24, 0.13, 0.01)), transform: float4x4(translation: Vec3(0, 1.12, back - 0.003)))
        for k in 0..<5 {
            m.append(MeshBuilder.box(size: Vec3(0.18, 0.008, 0.008)), transform: float4x4(translation: Vec3(0, 1.08 + Float(k) * 0.02, back - 0.009)))
        }
        m.append(MeshBuilder.cylinder(radius: 0.008, height: 0.12, segments: 10), transform: float4x4(translation: Vec3(0.14, 1.27, -0.42)))
        m.append(MeshBuilder.cylinder(radius: 0.018, height: 0.025, segments: 14),
                 transform: float4x4(translation: Vec3(-0.13, 1.18, back - 0.012)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
        return m
    }

    /// One hose (body frame) along the measured route, `side` −1 left / +1 right, with end fittings.
    static func hose(side: Float) -> MeshData {
        let pts = hoseRight.map { Vec3($0.x * side, $0.y, $0.z) }
        return MeshBuilder.tube(points: pts, radius: hoseRadius, radialSegments: 14, samplesPerSpan: 10)
    }

    /// Metal fittings where the hoses meet the PLSS and the chest unit.
    static func hoseFittings() -> MeshData {
        var m = MeshData()
        for side in [Float(-1), 1] {
            for (i, j) in [(0, 1), (hoseRight.count - 1, hoseRight.count - 2)] {
                let p = Vec3(hoseRight[i].x * side, hoseRight[i].y, hoseRight[i].z)
                let q = Vec3(hoseRight[j].x * side, hoseRight[j].y, hoseRight[j].z)
                let d = simd_normalize(q - p)
                let up = Vec3(0, 1, 0)
                let ax = simd_normalize(simd_cross(up, d) + Vec3(0, 0, 1e-4))
                let rot = float4x4(columns: (Vec4(ax, 0), Vec4(d, 0), Vec4(simd_cross(ax, d), 0), Vec4(p + d * 0.012, 1)))
                m.append(MeshBuilder.cylinder(radius: hoseRadius * 1.45, height: 0.03, segments: 16), transform: rot)
            }
        }
        return m
    }

    /// Chest display and control unit (frame: body (0, 0.80, 0.205)): a bevelled case with knobs, a purge valve and
    /// a recessed display.
    static func chestUnit() -> MeshData {
        var m = MeshData()
        m.append(MeshBuilder.box(size: Vec3(0.19, 0.10, 0.05)))
        m.append(MeshBuilder.box(size: Vec3(0.17, 0.08, 0.06)))
        for x in [Float(-0.07), 0.07] {
            m.append(MeshBuilder.cylinder(radius: 0.014, height: 0.022, segments: 16),
                     transform: float4x4(translation: Vec3(x, 0.022, 0.035)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
        }
        m.append(MeshBuilder.cylinder(radius: 0.01, height: 0.03, segments: 12),
                 transform: float4x4(translation: Vec3(0.085, -0.05, 0.01)))
        // hose connectors on its lower corners
        for x in [Float(-0.084), 0.084] {
            m.append(MeshBuilder.cylinder(radius: 0.017, height: 0.022, segments: 16), transform: float4x4(translation: Vec3(x, -0.06, 0.003)))
        }
        return m
    }

    /// The chest unit's display and status lights (emissive).
    static func chestDisplay() -> MeshData {
        var m = MeshData()
        m.append(MeshBuilder.box(size: Vec3(0.07, 0.035, 0.004)), transform: float4x4(translation: Vec3(0, 0.012, 0.031)))
        for x in [Float(-0.05), -0.035, 0.035, 0.05] {
            m.append(PotMesh.ellipsoid(Vec3(0.006, 0.006, 0.004), at: Vec3(x, -0.022, 0.031), rings: 5, segments: 8))
        }
        return m
    }

    /// Floodlight housings on the shoulder straps (body frame): short aluminium cans aimed forward and down.
    static func floodHousings() -> MeshData {
        var m = MeshData()
        for p in floodMounts {
            let t = float4x4(translation: p) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2 + floodDown)
            // walked front (+y, the lens end) to back, so the faces point out
            var can = MeshBuilder.lathe([SIMD2(0.024, 0.024), SIMD2(0.028, 0.022), SIMD2(0.026, 0.0), SIMD2(0.02, -0.022),
                                         SIMD2(0.0, -0.022)], segments: 20, creaseDegrees: 40)
            can.append(MeshBuilder.box(size: Vec3(0.04, 0.03, 0.012)), transform: float4x4(translation: Vec3(0, -0.02, -0.024)))
            m.append(can, transform: t)
        }
        return m
    }

    /// Floodlight lenses (emissive, drawn when the lights are on).
    static func floodLenses() -> MeshData {
        var m = MeshData()
        for p in floodMounts {
            let t = float4x4(translation: p) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2 + floodDown)
            m.append(PotMesh.cap(radius: 0.024, maxAngle: 0.9, rings: 5, segments: 20), transform: t * float4x4(translation: Vec3(0, 0.004, 0)))
        }
        return m
    }

    /// Where the floodlights shine from and toward (body frame): the midpoint of the two lamps and their aim.
    static var floodCentre: Vec3 { (floodMounts[0] + floodMounts[1]) * 0.5 + Vec3(0, 0, 0.03) }
    static var floodAim: Vec3 { simd_normalize(Vec3(0, -sinf(floodDown), cosf(floodDown))) }
}
