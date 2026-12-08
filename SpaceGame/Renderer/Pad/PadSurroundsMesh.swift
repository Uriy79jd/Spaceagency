// PadSurroundsMesh.swift — everything around the mount: the GSE tank farm east of the apron (vertical LOX / LCH4 /
// LN2 tanks, horizontal tanks on saddles, the pump skid), the pipe rack on H-frames carrying the propellant lines to
// the valve skid by the plinth, the lines into the plinth and up the tower to the QD arm hinges, tall light poles,
// and the perimeter fence. Every grounded part stands on PadAssembly.supportY (apron / tank slab / the terrain
// height function).
// Depends on: PadAssembly, LaunchPadLayout, LaunchTowerMesh (hinge points), MeshBuilder.

import simd
import Foundation

enum PadSurroundsMesh {

    static func build(_ a: inout PadAssembly) {
        buildTankFarm(&a)
        buildPipeRack(&a)
        buildLightPoles(&a)
        buildFence(&a)
    }

    static let skidMin = Vec3(104, LaunchPadLayout.tankSlabTop, -22)
    static let skidMax = Vec3(110, 5.2, -16)
    static let valveMin = Vec3(18, 0, -21)
    static let valveMax = Vec3(22, 5.2, -17)

    // MARK: tank farm

    static func buildTankFarm(_ a: inout PadAssembly) {
        let lo = LaunchPadLayout.tankFarmMin, hi = LaunchPadLayout.tankFarmMax
        let top = LaunchPadLayout.tankSlabTop
        a.add("gse.slab", on: [.ground], .apron, PadAssembly.box(Vec3(lo.x, -0.4, lo.y), Vec3(hi.x, top, hi.y)))
        // vertical tanks on ring footings
        for (i, x) in [Float(112), 124, 136].enumerated() {
            let c = Vec3(x, top, -40)
            let n = "gse.vtank.\(i)"
            a.add(n + ".footing", on: [.piece("gse.slab")], .apron, PadAssembly.cylinder(base: c, radius: 4.3, height: 0.5, segments: 40))
            let R: Float = 3.75, H: Float = 26
            let prof: [SIMD2<Float>] = [SIMD2(0, H + 1.6), SIMD2(1.6, H + 1.35), SIMD2(2.9, H + 0.8), SIMD2(R, H), SIMD2(R, 0.0), SIMD2(0, 0.0)]
            var t = MeshData()
            t.append(MeshBuilder.lathe(prof, segments: 48), transform: float4x4(translation: c + Vec3(0, 0.5, 0)))
            a.add(n, on: [.piece(n + ".footing")], .tank, t)
            // stiffener rings + a caged ladder up the side
            var rings = MeshData()
            var y: Float = 3
            while y < H { rings.append(MeshBuilder.torus(major: R + 0.05, minor: 0.08, majorSegments: 48, minorSegments: 6), transform: float4x4(translation: c + Vec3(0, 0.5 + y, 0))); y += 4 }
            a.add(n + ".rings", on: [.piece(n)], .pipe, rings)
            var ladder = MeshData()
            for dz in [Float(-0.3), 0.3] { ladder.append(PadAssembly.rod(c + Vec3(-R - 0.35, 0.5, dz), c + Vec3(-R - 0.35, H + 1.0, dz), radius: 0.03, segments: 6)) }
            ladder.append(PadAssembly.box(Vec3(c.x - R - 0.36, c.y + 0.5, c.z - 0.32), Vec3(c.x - R + 0.02, c.y + H + 0.5, c.z - 0.28)))
            a.add(n + ".ladder", on: [.piece(n)], .rail, ladder)
            // outlet line from the tank foot into the pump skid
            let p0 = c + Vec3(0, 1.6, R - 0.2)
            let p1 = Vec3(x, 1.6, -30), p2 = Vec3(skidMin.x + 0.6, 1.6 + Float(i) * 0.9, (skidMin.z + skidMax.z) / 2)
            a.add(n + ".outlet", on: [.piece(n), .piece("gse.pumpSkid")], .frost,
                  MeshBuilder.tube(points: [p0, p1, Vec3(x - 3, 1.6, -24), p2], radius: 0.22, radialSegments: 12, samplesPerSpan: 10),
                  anchors: [p0, p2])
        }
        // horizontal tanks on saddles
        for (i, x0) in [Float(116), 132].enumerated() {
            for (j, z) in [Float(-14), -9].enumerated() {
                let n = "gse.htank.\(i).\(j)"
                let R: Float = 1.8, L: Float = 13
                let cy: Float = top + 1.0 + R
                var t = MeshData()
                let prof: [SIMD2<Float>] = [SIMD2(0, L / 2 + 0.9), SIMD2(1.3, L / 2 + 0.6), SIMD2(R, L / 2), SIMD2(R, -L / 2), SIMD2(1.3, -L / 2 - 0.6), SIMD2(0, -L / 2 - 0.9)]
                t.append(MeshBuilder.lathe(prof, segments: 36), transform: float4x4(translation: Vec3(x0, cy, z)) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: .pi / 2))
                a.add(n, on: [.piece(n + ".saddle0"), .piece(n + ".saddle1")], .tank, t)
                for (k, dx) in [Float(-4), 4].enumerated() {
                    a.add(n + ".saddle\(k)", on: [.piece("gse.slab")], .apron, PadAssembly.box(Vec3(x0 + dx - 0.4, top, z - 1.3), Vec3(x0 + dx + 0.4, top + 1.0 + 0.25, z + 1.3)))
                }
            }
        }
        a.add("gse.pumpSkid", on: [.piece("gse.slab")], .paintedArm, PadAssembly.box(skidMin, skidMax))
        var skidTop = MeshData()
        for k in 0..<4 { skidTop.append(PadAssembly.cylinder(base: Vec3(skidMin.x + 0.9 + Float(k) * 1.4, skidMax.y, -19), radius: 0.45, height: 1.0, segments: 16)) }
        a.add("gse.pumpMotors", on: [.piece("gse.pumpSkid")], .pipe, skidTop)
    }

    // MARK: pipe rack + lines

    static let rackZ: Float = -19
    static let rackY: Float = 4.0
    static let lines: [(Float, Float, PadMaterial)] = [(-0.9, 0.35, .frost), (0, 0.3, .frost), (0.9, 0.22, .pipe)]   // (z offset, radius)

    static func buildPipeRack(_ a: inout PadAssembly) {
        // H-frames every 6 m from the skid to the valve skid by the plinth
        var x: Float = skidMin.x - 3
        var k = 0
        while x > valveMax.x + 1 {
            let gy = PadAssembly.supportY(x, rackZ)
            var f = MeshData()
            for dz in [Float(-1.6), 1.6] { f.append(PadAssembly.box(Vec3(x - 0.15, gy - 0.3, rackZ + dz - 0.15), Vec3(x + 0.15, rackY, rackZ + dz + 0.15))) }
            f.append(PadAssembly.box(Vec3(x - 0.18, rackY - 0.3, rackZ - 1.8), Vec3(x + 0.18, rackY, rackZ + 1.8)))
            a.add("rack.frame.\(k)", on: [.ground], .galvanized, f)
            x -= 6
            k += 1
        }
        a.add("rack.valveSkid", on: [.ground], .paintedArm, PadAssembly.box(valveMin, valveMax))
        for (i, (dz, r, mat)) in lines.enumerated() {
            let y: Float = rackY + r
            let p0 = Vec3(skidMin.x + 0.1, y, rackZ + dz), p1 = Vec3(valveMax.x - 0.1, y, rackZ + dz)
            a.add("rack.line.\(i)", on: [.piece("gse.pumpSkid"), .piece("rack.valveSkid")], mat,
                  PadAssembly.rod(p0, p1, radius: r, segments: 14), anchors: [p0, p1])
            // into the plinth's north pier face
            let q0 = Vec3(valveMin.x + 0.1, 2.0 + Float(i) * 0.9, rackZ + dz * 0.5)
            let q1 = Vec3(14 - Float(i) * 1.5, 2.0 + Float(i) * 0.9, -Float(LaunchMount.plinthHalf) + 0.01)
            a.add("rack.toPlinth.\(i)", on: [.piece("rack.valveSkid"), .piece("plinth.pierNorth")], mat,
                  MeshBuilder.tube(points: [q0, Vec3(q0.x - 2.5, q0.y, q0.z), Vec3(q1.x, q1.y, q1.z - 1.5), q1], radius: r, radialSegments: 12, samplesPerSpan: 8),
                  anchors: [q0, q1])
        }
        // pipe shoes on every frame crossbar (lines rest on them)
        // risers up the tower's south column faces to the QD arm hinges (clamped to the columns every bay)
        let cf: Float = LaunchTowerMesh.half + LaunchTowerMesh.columnWidth / 2
        for (name, hinge) in [("shipQD", LaunchTowerMesh.shipQDHinge), ("boosterQD", LaunchTowerMesh.boosterQDHinge)] {
            let rz: Float = LaunchTowerMesh.zc + cf + 0.18
            let rx: Float = hinge.x + (hinge.x > 0 ? 0.75 : -0.75)
            let start = Vec3(valveMin.x + 0.1, 1.0, (valveMin.z + valveMax.z) / 2 + (hinge.x > 0 ? 1.2 : -1.2))
            let pts: [Vec3] = [start, Vec3(valveMin.x - 3, 0.6, -20.2), Vec3(rx + (hinge.x > 0 ? 2 : -2), 0.6, rz), Vec3(rx, 1.5, rz),
                               Vec3(rx, hinge.y - 3.0, rz), Vec3(hinge.x, hinge.y - 2.2, hinge.z)]
            a.add("riser." + name, on: [.piece("rack.valveSkid"), .piece(name + ".hinge")], .frost,
                  MeshBuilder.tube(points: pts, radius: 0.18, radialSegments: 12, samplesPerSpan: 6),
                  anchors: [start, Vec3(hinge.x, hinge.y - 2.2, hinge.z)])
            var clamps = MeshData()
            var yy: Float = LaunchTowerMesh.level(1)
            while yy < hinge.y - 3.5 {
                clamps.append(PadAssembly.box(Vec3(rx - 0.3, yy - 0.1, LaunchTowerMesh.zc + cf - 0.01), Vec3(rx + 0.3, yy + 0.1, rz + 0.22)))
                yy += LaunchTowerMesh.bay
            }
            a.add("riser." + name + ".clamps", on: [.piece("riser." + name)], .darkSteel, clamps)
        }
    }

    // MARK: light poles

    static func buildLightPoles(_ a: inout PadAssembly) {
        let spots: [SIMD2<Float>] = [SIMD2(-62, -40), SIMD2(62, -40), SIMD2(-62, 40), SIMD2(62, 40), SIMD2(86, 20), SIMD2(-86, -20)]
        for (i, s) in spots.enumerated() {
            let gy = PadAssembly.supportY(s.x, s.y)
            let n = "light.\(i)"
            let H: Float = 32
            a.add(n + ".base", on: [.ground], .apron, PadAssembly.box(Vec3(s.x - 1.0, gy - 0.6, s.y - 1.0), Vec3(s.x + 1.0, gy + 0.6, s.y + 1.0)))
            var pole = MeshData()
            pole.append(MeshBuilder.lathe([SIMD2(0.18, H), SIMD2(0.42, 0), SIMD2(0, 0)], segments: 16), transform: float4x4(translation: Vec3(s.x, gy + 0.6, s.y)))
            a.add(n + ".pole", on: [.piece(n + ".base")], .galvanized, pole)
            // head frame + six floodlights aimed at the mount
            let top = Vec3(s.x, gy + 0.6 + H, s.y)
            var head = MeshData()
            head.append(PadAssembly.box(at: top + Vec3(0, 0.15, 0), size: Vec3(3.2, 0.3, 1.2), yaw: atan2f(-s.x, -s.y) + .pi / 2))
            a.add(n + ".head", on: [.piece(n + ".pole")], .darkSteel, head)
            var lamps = MeshData()
            let toPad: Vec3 = simd_normalize(Vec3(-s.x, 0, -s.y))
            let side: Vec3 = simd_normalize(simd_cross(Vec3(0, 1, 0), toPad))
            for k in 0..<6 {
                let o: Float = (Float(k) - 2.5) * 0.5
                lamps.append(PadAssembly.box(at: top + side * o + toPad * 0.35 + Vec3(0, 0.45, 0), size: Vec3(0.42, 0.42, 0.2), yaw: atan2f(toPad.x, toPad.z)))
            }
            a.add(n + ".lamps", on: [.piece(n + ".head")], .lamp, lamps, shadow: false)
        }
    }

    // MARK: perimeter fence

    static func buildFence(_ a: inout PadAssembly) {
        var posts = PadInstanceGroup(name: "fence.posts", mat: .galvanized, lod0: PadAssembly.unitTube(segments: 8), lod1: PadAssembly.unitBox())
        var rails = PadInstanceGroup(name: "fence.rails", mat: .galvanized, lod0: PadAssembly.unitTube(segments: 6), lod1: PadAssembly.unitBox())
        posts.groundEnds = true
        posts.bothEnds = false
        posts.lodNear = 90; posts.lodFar = 450; posts.castsShadow = false
        rails.supportGroups = ["fence.posts"]
        rails.lodNear = 90; rails.lodFar = 450; rails.castsShadow = false
        let x0: Float = -100, x1: Float = 158, z0: Float = -62, z1: Float = 54
        let corners: [SIMD2<Float>] = [SIMD2(x0, z0), SIMD2(x1, z0), SIMD2(x1, z1), SIMD2(x0, z1)]
        for e in 0..<4 {
            let p0 = corners[e], p1 = corners[(e + 1) % 4]
            let len: Float = simd_length(p1 - p0)
            let n = Int((len / 3.0).rounded())
            var prev: Vec3? = nil
            for k in 0..<n {
                let q: SIMD2<Float> = p0 + (p1 - p0) * (Float(k) / Float(n))
                let gy = PadAssembly.supportY(q.x, q.y)
                let foot = Vec3(q.x, gy - 0.5, q.y), top = Vec3(q.x, gy + 2.4, q.y)
                posts.instances.append(PadAssembly.member(foot, top, width: 0.08))
                if let pr = prev {
                    for h in [Float(2.3), 1.2, 0.15] {
                        rails.instances.append(PadAssembly.member(Vec3(pr.x, pr.y + 0.5 + h, pr.z), Vec3(q.x, gy + h, q.y), width: 0.045))
                    }
                }
                prev = foot
            }
            // close the edge onto the next corner's first post
            if let pr = prev {
                let gy = PadAssembly.supportY(p1.x, p1.y)
                for h in [Float(2.3), 1.2, 0.15] {
                    rails.instances.append(PadAssembly.member(Vec3(pr.x, pr.y + 0.5 + h, pr.z), Vec3(p1.x, gy + h, p1.y), width: 0.045))
                }
            }
        }
        a.groups.append(posts)
        a.groups.append(rails)
    }
}
