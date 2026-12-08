// FlameTrenchMesh.swift — Starbase Pad B flame trench under the launch mount (Ren 2026-12-08, ref deluge_ref_ren.jpeg):
// a deep east–west trench through the plinth, angled precast concrete wall panels with real seams outside the plinth,
// the floor ramping back to grade at both ends, and in the middle the water-cooled steel flame deflector: two
// quarter-pipe ramps back to back (steep under the engines, flattening onto the floor), each lined with ~100 parallel
// steel cooling pipes (instanced, two LODs) that start in the big header manifold along the crest, with feed risers
// from the pier walls. The deluge water (GameEngine+Deluge) comes out of these ribs and the header.
// Depends on: PadAssembly, MeshBuilder, LaunchMount (all heights / the deflector curve).

import simd
import Foundation

enum FlameTrenchMesh {

    /// Rib pitch across the trench and pipe radius (water-cooled deflector pipes).
    static let ribPitch: Float = 0.14
    static let ribRadius: Float = 0.06
    static var ribCount: Int { Int((2 * Float(LaunchMount.trenchHalfWidth) - 0.3) / ribPitch) }

    static func h(_ x: Float) -> Float { Float(LaunchMount.deflectorHeight(x: Double(x))) }
    static func floorY(_ x: Float) -> Float { Float(LaunchMount.trenchFloorHeight(x: Double(x))) }

    static func build(_ a: inout PadAssembly) {
        let tw = Float(LaunchMount.trenchHalfWidth)
        let tl = Float(LaunchMount.trenchHalfLength)
        let ph = Float(LaunchMount.plinthHalf)
        let run = Float(LaunchMount.deflectorRun)
        let fl = Float(LaunchMount.trenchFloor)

        // ---- floor: one slab under the plinth + two that ramp back up to grade at the ends ----
        a.add("trench.floor.mid", on: [.piece("plinth.pierNorth"), .piece("plinth.pierSouth")], .trenchFloor, PadAssembly.box(Vec3(-ph, fl - 0.6, -tw), Vec3(ph, fl, tw)))
        for s in [Float(-1), 1] {
            let name = s > 0 ? "trench.floor.east" : "trench.floor.west"
            var m = MeshData()
            var x0: Float = ph
            let step: Float = 2.0
            while x0 < tl - 1e-3 {
                let x1: Float = min(x0 + step, tl)
                let y0 = floorY(x0), y1 = floorY(x1)
                let w0: Float = Float(LaunchMount.openTrenchHalfWidth(atY: Double(y0))), w1: Float = Float(LaunchMount.openTrenchHalfWidth(atY: Double(y1)))
                let ax0: Float = s * x0, ax1: Float = s * x1
                let nUp: Vec3 = simd_normalize(Vec3(-s * (y1 - y0), x1 - x0, 0))
                LaunchPadMesh.quad(&m, Vec3(ax0, y0, -w0), Vec3(ax0, y0, w0), Vec3(ax1, y1, -w1), Vec3(ax1, y1, w1), nUp)
                LaunchPadMesh.quad(&m, Vec3(ax0, y0 - 0.6, -w0), Vec3(ax0, y0 - 0.6, w0), Vec3(ax1, y1 - 0.6, -w1), Vec3(ax1, y1 - 0.6, w1), -nUp)
                x0 = x1
            }
            a.add(name, on: [.ground], .trenchFloor, m)

            // ---- angled precast wall panels (4 m wide, 2.5 cm seams, a dark backing wall behind the seams) ----
            for side in [Float(-1), 1] {
                var p0: Float = ph
                var k = 0
                var backing = MeshData()
                while p0 < tl - 0.5 {
                    let p1: Float = min(p0 + 4.0, tl)
                    let ga: Float = 0.0125
                    let xa: Float = p0 + (k == 0 ? 0 : ga), xb: Float = p1 - ga
                    let panel = wallPanel(xFrom: s * xa, xTo: s * xb, side: side, thickness: 0.45)
                    if !panel.vertices.isEmpty {
                        a.add("trench.wall.\(s > 0 ? "e" : "w").\(side > 0 ? "s" : "n").\(k)", on: [.piece(name)], .trenchWall, panel)
                    }
                    backing.append(wallPanel(xFrom: s * p0, xTo: s * p1, side: side, thickness: 0.7, offset: 0.45))
                    p0 = p1
                    k += 1
                }
                a.add("trench.wallBacking.\(s > 0 ? "e" : "w").\(side > 0 ? "s" : "n")", on: [.piece(name)], .trenchFloor, backing, shadow: false)
                // coping beam along the wall top at grade (meets the apron edge)
                let th = Float(LaunchMount.trenchTopHalfWidth)
                let xs0: Float = min(s * ph, s * tl), xs1: Float = max(s * ph, s * tl)
                a.add("trench.coping.\(s > 0 ? "e" : "w").\(side > 0 ? "s" : "n")", on: [.piece(s > 0 ? "apron.eastEnd" : "apron.westEnd"), .piece(side > 0 ? "apron.south" : "apron.north")],
                      .trenchWall, PadAssembly.box(Vec3(xs0, -0.5, side > 0 ? th : -th - 0.6), Vec3(xs1, 0.08, side > 0 ? th + 0.6 : -th)))
            }
        }

        // ---- deflector: steel backing plates on concrete ramp bodies, both directions ----
        for s in [Float(-1), 1] {
            let name = s > 0 ? "deflector.ramp.east" : "deflector.ramp.west"
            var m = MeshData()
            let nSeg = 48
            for k in 0..<nSeg {
                let u0: Float = Float(k) / Float(nSeg), u1: Float = Float(k + 1) / Float(nSeg)
                let xa: Float = run * u0 * u0, xb: Float = run * u1 * u1      // denser near the steep crest
                let ya = h(xa) - ribRadius * 0.2, yb = h(xb) - ribRadius * 0.2
                let nUp: Vec3 = simd_normalize(Vec3(-s * (yb - ya), xb - xa, 0))
                LaunchPadMesh.quad(&m, Vec3(s * xa, ya, -tw), Vec3(s * xa, ya, tw), Vec3(s * xb, yb, -tw), Vec3(s * xb, yb, tw), nUp)
                // side faces down to the floor (hidden against the pier walls, but closed)
                for zz in [-tw, tw] {
                    LaunchPadMesh.quad(&m, Vec3(s * xa, fl, zz), Vec3(s * xb, fl, zz), Vec3(s * xa, ya, zz), Vec3(s * xb, yb, zz), Vec3(0, 0, zz > 0 ? 1 : -1))
                }
            }
            a.add(name, on: [.piece("trench.floor.mid")], .darkSteel, m)
        }
        // header manifold along the crest (z), flanged, fed by risers out of both pier walls
        let crest = Float(LaunchMount.deflectorCrest)
        let mY: Float = crest - 0.15                    // the header sits ON the crest; the ribs start inside it
        var man = MeshData()
        man.append(PadAssembly.rod(Vec3(0, mY, -tw), Vec3(0, mY, tw), radius: 0.55, segments: 28))
        var zf: Float = -tw + 1
        while zf < tw - 0.5 {
            man.append(PadAssembly.rod(Vec3(0, mY, zf - 0.06), Vec3(0, mY, zf + 0.06), radius: 0.66, segments: 28))     // flanges
            zf += 2.0
        }
        a.add("deflector.manifold", on: [.piece("plinth.pierNorth"), .piece("plinth.pierSouth")], .manifold, man)
        var risers = MeshData()
        for zs in [-tw, tw] {
            let zi: Float = zs * 0.82
            risers.append(MeshBuilder.tube(points: [Vec3(0, mY + 0.5, zi), Vec3(0, mY + 2.2, zs * 0.9), Vec3(0, mY + 4.5, zs)], radius: 0.4,
                                           radialSegments: 16, samplesPerSpan: 10))
        }
        a.add("deflector.risers", on: [.piece("deflector.manifold")], .manifold, risers,
              anchors: [Vec3(0, mY + 0.5, -tw * 0.82), Vec3(0, mY + 0.5, tw * 0.82)])
        // the ribs: one curved pipe mesh per direction, instanced across the trench
        for s in [Float(-1), 1] {
            var g = PadInstanceGroup(name: s > 0 ? "deflector.ribs.east" : "deflector.ribs.west", mat: .ribSteel,
                                     lod0: ribMesh(dir: s, radial: 8, samples: 30), lod1: ribMesh(dir: s, radial: 4, samples: 12))
            g.supportPieces = ["deflector.manifold", "trench.floor.mid", s > 0 ? "trench.floor.east" : "trench.floor.west"]
            g.lodNear = 90; g.lodFar = 700
            g.castsShadow = false                       // deep in the trench (the walls / plinth shade it)
            let n = ribCount
            let z0: Float = -Float(n - 1) * ribPitch * 0.5
            for i in 0..<n {
                let z: Float = z0 + Float(i) * ribPitch
                let a0 = Vec3(s * ribStart, h(ribStart) + ribRadius, z)
                let b0 = Vec3(s * ribEnd, floorY(ribEnd) + ribRadius, z)
                g.instances.append(PadInstance(xform: float4x4(translation: Vec3(0, 0, z)), a: a0, b: b0, width: ribRadius * 2))
            }
            a.groups.append(g)
        }
        // cross ties under the ribs every 4 m (the rib saddles), one per ramp position
        var ties = MeshData()
        for s in [Float(-1), 1] {
            var x: Float = 2.0
            while x < run + 6 {
                let y: Float = (x < run ? h(x) : floorY(x)) + 0.01
                ties.append(PadAssembly.box(Vec3(s * x - 0.12, y - 0.1, -tw), Vec3(s * x + 0.12, y, tw)))
                x += 4
            }
        }
        a.add("deflector.ribSaddles", on: [.piece("deflector.ramp.east"), .piece("deflector.ramp.west")], .darkSteel, ties)
    }

    /// Ribs start inside the header manifold and run down the ramp and out along the floor.
    static let ribStart: Float = 0.25
    static var ribEnd: Float { Float(LaunchMount.deflectorRun) + 8 }

    /// One cooling pipe (local z = 0) along the deflector curve, then flat on the floor, ending in a cap.
    static func ribMesh(dir s: Float, radial: Int, samples: Int) -> MeshData {
        var pts: [Vec3] = []
        let run = Float(LaunchMount.deflectorRun)
        for k in 0...samples {
            let u: Float = Float(k) / Float(samples)
            let x: Float = ribStart + (run - ribStart) * u * u
            pts.append(Vec3(s * x, h(x) + ribRadius, 0))
        }
        pts.append(Vec3(s * (run + 4), floorY(run + 4) + ribRadius, 0))
        pts.append(Vec3(s * ribEnd, floorY(ribEnd) + ribRadius, 0))
        return MeshBuilder.tube(points: pts, radius: ribRadius, radialSegments: radial, samplesPerSpan: 1, capEnds: true)
    }

    /// One angled wall panel between x = xFrom…xTo on the trench side `side` (±z), from the floor up to grade,
    /// `thickness` behind its face, `offset` further back (the backing wall).
    static func wallPanel(xFrom: Float, xTo: Float, side: Float, thickness: Float, offset: Float = 0) -> MeshData {
        var m = MeshData()
        let fl = Float(LaunchMount.trenchFloor)
        let tw = Float(LaunchMount.trenchHalfWidth), th = Float(LaunchMount.trenchTopHalfWidth)
        // face plane: z = side·(tw + (th − tw)·(y − fl)/(−fl)); outward normal leans away from the trench centre
        let slope: Float = (th - tw) / -fl
        let nOut: Vec3 = simd_normalize(Vec3(0, slope, -side))                     // face normal (into the trench, tilted up)
        func zAt(_ y: Float) -> Float { side * (tw + slope * (y - fl)) }
        let back: Vec3 = -nOut * (offset)
        let deep: Vec3 = -nOut * (offset + thickness)
        let yA = floorY(abs(xFrom)), yB = floorY(abs(xTo))
        if yA > -0.05 && yB > -0.05 { return m }
        let fa0 = Vec3(xFrom, yA, zAt(yA)) + back, fb0 = Vec3(xTo, yB, zAt(yB)) + back
        let fa1 = Vec3(xFrom, 0, zAt(0)) + back, fb1 = Vec3(xTo, 0, zAt(0)) + back
        LaunchPadMesh.quad(&m, fa0, fb0, fa1, fb1, nOut)
        let ba0 = fa0 - back + deep, bb0 = fb0 - back + deep, ba1 = fa1 - back + deep, bb1 = fb1 - back + deep
        LaunchPadMesh.quad(&m, ba0, bb0, ba1, bb1, -nOut)
        let ex: Vec3 = Vec3(xTo > xFrom ? 1 : -1, 0, 0)
        LaunchPadMesh.quad(&m, fa0, fa1, ba0, ba1, -ex)
        LaunchPadMesh.quad(&m, fb0, fb1, bb0, bb1, ex)
        LaunchPadMesh.quad(&m, fa1, fb1, ba1, bb1, Vec3(0, 1, 0))
        LaunchPadMesh.quad(&m, fa0, fb0, ba0, bb0, Vec3(0, -1, 0))
        return m
    }
}
