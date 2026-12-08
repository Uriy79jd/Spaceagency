// LaunchPadMesh.swift — the TSR launch mount, Starbase Pad B style (Ren 2026-12-08, ref work/olm_ref_ren.jpeg): a massive
// square concrete plinth straddling the east–west flame trench, a steel deck with bolt plates, a round engine opening
// ringed by 20 white hold-down clamps (the TSR's Ø5.8 m skirt stands on their jaws at LaunchMount.seatHeight), the
// engine-shielding vanes under the ring, white equipment houses on the deck (one with SPACEX on its roof), the BQD
// hood, railings and the gangway to the tower. Also the pad layout (LaunchPadLayout) and `LaunchPadMesh.assembly()`,
// which calls the trench, tower and surroundings builders.
// Depends on: PadAssembly, MeshBuilder, LaunchMount (Physics), StackAssembly (vehicle radius / heights).

import simd
import Foundation

/// Pad numbers the renderer / engine read (all derived from LaunchMount; pad frame, metres).
struct LaunchPadConfig {
    var mountHeight = Float(LaunchMount.seatHeight)        // booster aft plane (vehicle origin) on the clamp jaws
    static let standard = LaunchPadConfig()
    /// Where the vehicle frame origin sits in the pad frame.
    var vehicleOrigin: Vec3 { Vec3(0, mountHeight, 0) }
}

/// World placement of the TSR pad at the Texas site, 110 m south (+Z) of the TV-1 pad (TV1Site.padCenter = (−400, 0, 0)).
/// The trench runs east–west (±x), so its exhaust never points at the TV-1 pad; the tower stands north of the plinth.
enum LaunchPadSite {
    static let center = DVec3(-400, 0, 110)
}

/// Where everything on the pad is (pad frame).
enum LaunchPadLayout {
    static let apronMin = SIMD2<Float>(-92, -48)            // concrete apron (x, z)
    static let apronMax = SIMD2<Float>(92, 46)
    static let towerCenter = SIMD2<Float>(0, -26.5)         // lattice tower (x, z), north of the plinth
    static let towerHalf: Float = 4.8                       // column centrelines at ±4.8 m
    static let towerTop: Float = 146.0
    static let tankFarmMin = SIMD2<Float>(98, -52)          // GSE tank farm slab, east of the apron
    static let tankFarmMax = SIMD2<Float>(150, -6)
    static let tankSlabTop: Float = 0.4

    static func onApron(_ x: Float, _ z: Float) -> Bool {
        if x < apronMin.x || x > apronMax.x || z < apronMin.y || z > apronMax.y { return false }
        let ph = Float(LaunchMount.plinthHalf)
        if abs(x) < ph && abs(z) < ph { return false }                          // the plinth stands there
        let th = Float(LaunchMount.trenchTopHalfWidth), tl = Float(LaunchMount.trenchHalfLength)
        if abs(z) < th && abs(x) < tl { return false }                          // open flame trench
        return true
    }
    static func onTankFarmSlab(_ x: Float, _ z: Float) -> Bool {
        x >= tankFarmMin.x && x <= tankFarmMax.x && z >= tankFarmMin.y && z <= tankFarmMax.y
    }
}

enum LaunchPadMesh {

    /// The whole pad complex (static pieces, instanced members, movers).
    static func assembly() -> PadAssembly {
        var a = PadAssembly()
        buildApron(&a)
        buildMount(&a)
        FlameTrenchMesh.build(&a)
        LaunchTowerMesh.build(&a)
        PadSurroundsMesh.build(&a)
        return a
    }

    // MARK: apron

    static func buildApron(_ a: inout PadAssembly) {
        let lo = LaunchPadLayout.apronMin, hi = LaunchPadLayout.apronMax
        let ph = Float(LaunchMount.plinthHalf), th = Float(LaunchMount.trenchTopHalfWidth), tl = Float(LaunchMount.trenchHalfLength)
        let t: Float = 0.6
        // slabs around the plinth and the trench opening (top at grade, y = 0)
        let slabs: [(String, SIMD2<Float>, SIMD2<Float>)] = [
            ("apron.north", SIMD2(lo.x, lo.y), SIMD2(hi.x, -th)),
            ("apron.south", SIMD2(lo.x, th), SIMD2(hi.x, hi.y)),
            ("apron.westEnd", SIMD2(lo.x, -th), SIMD2(-tl, th)),
            ("apron.eastEnd", SIMD2(tl, -th), SIMD2(hi.x, th)),
        ]
        for (name, p0, p1) in slabs {
            var m = MeshData()
            if name == "apron.north" || name == "apron.south" {
                // leave the plinth footprint open (the block stands on its own foundation)
                let zIn: Float = name == "apron.north" ? -ph : ph
                let zA: Float = min(p0.y, p1.y), zB: Float = max(p0.y, p1.y)
                let zPl0: Float = name == "apron.north" ? zIn : zA, zPl1: Float = name == "apron.north" ? zB : zIn
                m.append(PadAssembly.box(Vec3(p0.x, -t, zA), Vec3(-ph, 0, zB)))
                m.append(PadAssembly.box(Vec3(ph, -t, zA), Vec3(p1.x, 0, zB)))
                let zr0: Float = name == "apron.north" ? zA : zPl1, zr1: Float = name == "apron.north" ? zPl0 : zB
                m.append(PadAssembly.box(Vec3(-ph, -t, zr0), Vec3(ph, 0, zr1)))
            } else {
                m.append(PadAssembly.box(Vec3(p0.x, -t, p0.y), Vec3(p1.x, 0, p1.y)))
            }
            a.add(name, on: [.ground], .apron, m)
        }
        // painted markings: yellow keep-out lines around the plinth and along the trench coping
        var paint = MeshData()
        for s in [Float(-1), 1] {
            paint.append(PadAssembly.box(Vec3(-ph - 2.2, 0, s * (ph + 2.0) - 0.1), Vec3(ph + 2.2, 0.006, s * (ph + 2.0) + 0.1)))
            paint.append(PadAssembly.box(Vec3(ph + 2.0, 0, s * (th + 1.5) - 0.1), Vec3(tl, 0.006, s * (th + 1.5) + 0.1)))
            paint.append(PadAssembly.box(Vec3(-tl, 0, s * (th + 1.5) - 0.1), Vec3(-ph - 2.0, 0.006, s * (th + 1.5) + 0.1)))
        }
        a.add("apron.markings", on: [.piece("apron.north"), .piece("apron.south")], .rail, paint, shadow: false)
    }

    // MARK: mount

    static func buildMount(_ a: inout PadAssembly) {
        let ph = Float(LaunchMount.plinthHalf)
        let tw = Float(LaunchMount.trenchHalfWidth)
        let floorY = Float(LaunchMount.trenchFloor)
        let deckTop = Float(LaunchMount.deckTop)
        let concTop: Float = deckTop - Float(LaunchMount.deckSteel)
        let bridgeBot = Float(LaunchMount.bridgeBottom)
        let rOpen = Float(LaunchMount.openingRadius)

        // plinth: two piers either side of the trench (down to the trench floor) + the bridge over it with the opening
        a.add("plinth.pierNorth", on: [.ground], .plinth, PadAssembly.box(Vec3(-ph, floorY - 0.6, -ph), Vec3(ph, concTop, -tw)))
        a.add("plinth.pierSouth", on: [.ground], .plinth, PadAssembly.box(Vec3(-ph, floorY - 0.6, tw), Vec3(ph, concTop, ph)))
        a.add("plinth.bridge", on: [.piece("plinth.pierNorth")], .plinth,
              slabWithHole(x0: -ph, x1: ph, z0: -tw, z1: tw, y0: bridgeBot, y1: concTop, hole: rOpen + 0.4))
        // chamfered coping strips along the plinth top edges (the tan band in the photo)
        var cope = MeshData()
        for s in [Float(-1), 1] {
            cope.append(PadAssembly.box(Vec3(-ph - 0.25, concTop - 1.2, s * ph - 0.25), Vec3(ph + 0.25, concTop, s * ph + 0.25)))
            cope.append(PadAssembly.box(Vec3(s * ph - 0.25, concTop - 1.2, -ph - 0.25), Vec3(s * ph + 0.25, concTop, ph + 0.25)))
        }
        a.add("plinth.coping", on: [.piece("plinth.pierNorth")], .plinth, cope)

        // steel deck plate with the round opening, and its bolt plates (instanced)
        a.add("deck.plate", on: [.piece("plinth.bridge")], .deckSteel,
              slabWithHole(x0: -ph, x1: ph, z0: -ph, z1: ph, y0: concTop, y1: deckTop, hole: rOpen))
        var plates = PadInstanceGroup(name: "deck.boltPlates", mat: .deckSteel, lod0: PadAssembly.unitBox(), lod1: PadAssembly.unitBox())
        var bolts = PadInstanceGroup(name: "deck.bolts", mat: .boltSteel, lod0: PadAssembly.unitTube(segments: 8), lod1: PadAssembly.unitBox())
        plates.supportPieces = ["deck.plate"]
        plates.lodNear = 80; plates.lodFar = 260
        bolts.supportGroups = ["deck.boltPlates"]
        bolts.lodNear = 40; bolts.lodFar = 120
        bolts.castsShadow = false; plates.castsShadow = false
        plates.bothEnds = false; bolts.bothEnds = false
        var gx: Float = -ph + 1.25
        while gx < ph - 1 {
            var gz: Float = -ph + 1.25
            while gz < ph - 1 {
                let r: Float = simd_length(SIMD2<Float>(gx, gz))
                if r > rOpen + 0.9 && !deckOccupied(gx, gz) {
                    let p0 = Vec3(gx, deckTop, gz)
                    plates.instances.append(PadAssembly.member(p0, p0 + Vec3(0, 0.035, 0), width: 0.62))
                    for (bx, bz) in [(Float(-0.2), Float(-0.2)), (0.2, -0.2), (-0.2, 0.2), (0.2, 0.2)] {
                        let q = p0 + Vec3(bx, 0.035, bz)
                        bolts.instances.append(PadAssembly.member(q, q + Vec3(0, 0.05, 0), width: 0.07))
                    }
                }
                gz += 2.5
            }
            gx += 2.5
        }
        a.groups.append(plates)
        a.groups.append(bolts)

        // hold-down ring (sits in the deck opening, flush with the deck) and 20 clamps standing on it
        let seat = Float(LaunchMount.seatHeight)
        let ringIn = Float(LaunchMount.seatInner), ringTopY = deckTop, ringBotY: Float = deckTop - 1.2
        a.add("holddown.ring", on: [.piece("deck.plate")], .darkSteel,
              MeshBuilder.lathe([SIMD2(ringIn, ringTopY), SIMD2(rOpen, ringTopY), SIMD2(rOpen, ringBotY), SIMD2(ringIn, ringBotY), SIMD2(ringIn, ringTopY)],
                                segments: 72, creaseDegrees: 30))
        let skirtR = Float(StackAssembly.radius)
        let n = LaunchMount.clampCount
        for i in 0..<n {
            let ang: Float = (Float(i) + 0.5) / Float(n) * 2 * .pi
            let dir = Vec3(sinf(ang), 0, cosf(ang))
            // body: white box with a sloped outer face, on the ring
            let bodyTop: Float = seat - 0.15
            var body = MeshData()
            let r0: Float = 3.05, r1: Float = 4.45
            body.append(MeshBuilder.box(size: Vec3(0.95, bodyTop - deckTop, r1 - r0)),
                        transform: float4x4(translation: dir * ((r0 + r1) / 2) + Vec3(0, (deckTop + bodyTop) / 2, 0)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: ang))
            a.add("clamp.body.\(i)", on: [.piece("holddown.ring")], .clampWhite, body)
            // jaw: the seat the skirt stands on (top exactly at the seat height), reaching in under the skirt
            var jaw = MeshData()
            let j0: Float = skirtR - 0.12, j1: Float = r0 + 0.05
            jaw.append(MeshBuilder.box(size: Vec3(0.6, seat - (bodyTop - 0.45), j1 - j0)),
                       transform: float4x4(translation: dir * ((j0 + j1) / 2) + Vec3(0, (seat + bodyTop - 0.45) / 2, 0)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: ang))
            a.add("clamp.jaw.\(i)", on: [.piece("clamp.body.\(i)")], .darkSteel, jaw)
            // hydraulic actuator lying on the body top
            let hy: Float = bodyTop + 0.13
            a.add("clamp.actuator.\(i)", on: [.piece("clamp.body.\(i)")], .pipe,
                  PadAssembly.rod(dir * 4.25 + Vec3(0, hy, 0), dir * 3.25 + Vec3(0, hy, 0), radius: 0.13, segments: 12))
        }
        // engine-shielding vanes under the ring (the spoked ring seen from the trench, ref deluge_ref_ren.jpeg)
        var vanes = MeshData()
        for i in 0..<40 {
            let ang: Float = Float(i) / 40 * 2 * .pi
            let dir = Vec3(sinf(ang), 0, cosf(ang))
            let r0: Float = ringIn + 0.2, r1: Float = rOpen - 0.05
            vanes.append(MeshBuilder.box(size: Vec3(0.12, 2.6, r1 - r0)),
                         transform: float4x4(translation: dir * ((r0 + r1) / 2) + Vec3(0, ringBotY - 1.3, 0)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: ang))
        }
        vanes.append(MeshBuilder.lathe([SIMD2(rOpen - 0.05, ringBotY), SIMD2(rOpen - 0.05, ringBotY - 2.6), SIMD2(rOpen - 0.2, ringBotY - 2.6),
                                        SIMD2(rOpen - 0.2, ringBotY)], segments: 72))
        a.add("holddown.shieldVanes", on: [.piece("holddown.ring")], .darkSteel, vanes)

        buildDeckEquipment(&a)
    }

    /// Deck spots taken by houses / hood rails (no bolt plates there).
    static func deckOccupied(_ x: Float, _ z: Float) -> Bool {
        for (c, h) in houseSpots where abs(x - c.x) < h.x + 0.6 && abs(z - c.y) < h.y + 0.6 { return true }
        if abs(x) < 2.2 && z > 4.6 && z < 10.2 { return true }                     // BQD hood rails
        return false
    }

    /// Equipment houses on the deck (centre x z, half-size x z): the big north-west house, the SPACEX house on the
    /// south edge, small cabinets at the corners and edges (ref olm_ref_ren.jpeg).
    static let houseSpots: [(SIMD2<Float>, SIMD2<Float>)] = [
        (SIMD2(0, 12.9), SIMD2(3.9, 2.1)),           // SPACEX house
        (SIMD2(-10.4, 9.6), SIMD2(2.6, 2.4)),        // big house
        (SIMD2(13.6, 13.6), SIMD2(1.1, 1.1)),
        (SIMD2(-13.8, -13.4), SIMD2(1.0, 1.2)),
        (SIMD2(13.8, -9.0), SIMD2(1.0, 1.0)),
        (SIMD2(13.8, 5.5), SIMD2(1.0, 1.4)),
    ]

    static func buildDeckEquipment(_ a: inout PadAssembly) {
        let deckTop = Float(LaunchMount.deckTop)
        let ph = Float(LaunchMount.plinthHalf)
        let heights: [Float] = [3.4, 4.4, 2.3, 2.3, 2.1, 2.4]
        for (i, (c, h)) in houseSpots.enumerated() {
            let name = i == 0 ? "house.spacex" : "house.\(i)"
            let H = heights[i]
            a.add(name, on: [.piece("deck.plate")], .houseWhite, PadAssembly.box(Vec3(c.x - h.x, deckTop, c.y - h.y), Vec3(c.x + h.x, deckTop + H, c.y + h.y)))
            // door on the face toward the ring, roof AC unit / vent, a grille
            let toRing: Float = c.y > 0 ? -1 : 1
            let fz: Float = c.y + toRing * h.y
            a.add(name + ".door", on: [.piece(name)], .darkSteel,
                  PadAssembly.box(Vec3(c.x - 0.5, deckTop, fz - (toRing < 0 ? 0.05 : 0)), Vec3(c.x + 0.5, deckTop + 2.1, fz + (toRing > 0 ? 0.05 : 0))))
            a.add(name + ".roofUnit", on: [.piece(name)], .pipe,
                  PadAssembly.box(Vec3(c.x + h.x * 0.2, deckTop + H, c.y - h.y * 0.5), Vec3(c.x + h.x * 0.8, deckTop + H + 0.7, c.y + h.y * 0.1)))
        }
        // "SPACEX" painted on the SPACEX house roof (stroke font; reads from above like the reference photo)
        let roofY: Float = deckTop + heights[0]
        a.add("house.spacex.lettering", on: [.piece("house.spacex")], .letters, letters("SPACEX", origin: Vec3(-3.0, roofY, 12.2), height: 1.3), shadow: false)

        // BQD hood on rails (+z of the ring): slides back at liftoff (mover .bqdHood); its saddle meets the skirt
        let seat = Float(LaunchMount.seatHeight)
        let skirtR = Float(StackAssembly.radius)
        var rails = MeshData()
        for x in [Float(-1.4), 1.4] { rails.append(PadAssembly.box(Vec3(x - 0.15, deckTop, 4.75), Vec3(x + 0.15, deckTop + 0.15, 10.0))) }
        a.add("bqd.rails", on: [.piece("deck.plate")], .darkSteel, rails)
        let hoodBase: Float = deckTop + 0.15
        a.add("bqd.hood", on: [.piece("bqd.rails")], .houseWhite, PadAssembly.box(Vec3(-1.7, hoodBase, 5.3), Vec3(1.7, hoodBase + 2.6, 8.9)), mover: .bqdHood)
        a.add("bqd.snout", on: [.piece("bqd.hood")], .clampWhite, PadAssembly.box(Vec3(-0.9, seat + 0.1, skirtR + 0.18), Vec3(0.9, seat + 1.0, 5.3)), mover: .bqdHood)
        a.add("bqd.saddle", on: [.vehicle], .darkSteel, saddle(radius: skirtR, thickness: 0.18, halfAngle: 0.3, y0: seat + 0.1, y1: seat + 1.0, facing: 0),
              mover: .bqdHood, anchors: [Vec3(0, seat + 0.55, skirtR)])
        a.pivots[.bqdHood] = (Vec3(0, hoodBase, 7), Vec3(0, 0, 1))
        // umbilical hoses from the hood down into the deck
        var hoses = MeshData()
        for x in [Float(-1.0), 0, 1.0] {
            hoses.append(MeshBuilder.tube(points: [Vec3(x, hoodBase + 1.2, 8.9), Vec3(x, hoodBase + 0.6, 9.8), Vec3(x, deckTop + 0.12, 10.6)], radius: 0.12,
                                          radialSegments: 10, samplesPerSpan: 8))
        }
        a.add("bqd.hoses", on: [.piece("bqd.hood")], .hose, hoses, mover: .bqdHood)

        // railings along the deck edges (posts + two rails), instanced
        var posts = PadInstanceGroup(name: "deck.railPosts", mat: .rail, lod0: PadAssembly.unitBox(), lod1: PadAssembly.unitBox())
        posts.supportPieces = ["deck.plate", "plinth.coping"]
        posts.lodNear = 120; posts.lodFar = 500
        posts.bothEnds = false
        var rails2 = PadInstanceGroup(name: "deck.rails", mat: .rail, lod0: PadAssembly.unitTube(segments: 8), lod1: PadAssembly.unitBox())
        rails2.supportGroups = ["deck.railPosts"]
        rails2.lodNear = 120; rails2.lodFar = 500
        let e: Float = ph - 0.3
        // north edge (gap for the tower gangway at x = −1.2…1.2), west and east edges (over the trench portals)
        let runs: [(Vec3, Vec3)] = [(Vec3(-e, 0, -e), Vec3(-1.4, 0, -e)), (Vec3(1.4, 0, -e), Vec3(e, 0, -e)),
                                    (Vec3(-e, 0, -e), Vec3(-e, 0, e)), (Vec3(e, 0, -e), Vec3(e, 0, e))]
        for (p0, p1) in runs {
            let len: Float = simd_length(p1 - p0)
            let nSeg = max(Int((len / 2.0).rounded()), 1)
            var prev: Vec3? = nil
            for k in 0...nSeg {
                let p: Vec3 = p0 + (p1 - p0) * (Float(k) / Float(nSeg))
                let foot = Vec3(p.x, deckTop, p.z), top = Vec3(p.x, deckTop + 1.1, p.z)
                posts.instances.append(PadAssembly.member(foot, top, width: 0.06))
                if let q = prev {
                    rails2.instances.append(PadAssembly.member(Vec3(q.x, deckTop + 1.07, q.z), Vec3(p.x, deckTop + 1.07, p.z), width: 0.05))
                    rails2.instances.append(PadAssembly.member(Vec3(q.x, deckTop + 0.55, q.z), Vec3(p.x, deckTop + 0.55, p.z), width: 0.04))
                }
                prev = p
            }
        }
        a.groups.append(posts)
        a.groups.append(rails2)
    }

    // MARK: geometry helpers

    /// Rectangular slab (x0…x1, z0…z1, y0…y1) with a round vertical hole of radius `hole` at the origin.
    static func slabWithHole(x0: Float, x1: Float, z0: Float, z1: Float, y0: Float, y1: Float, hole: Float) -> MeshData {
        var m = MeshData()
        let seg = 96
        func rect(_ ang: Float, _ y: Float) -> Vec3 {
            let dx = sinf(ang), dz = cosf(ang)
            let sx: Float = dx > 1e-6 ? x1 / dx : (dx < -1e-6 ? x0 / dx : .greatestFiniteMagnitude)
            let sz: Float = dz > 1e-6 ? z1 / dz : (dz < -1e-6 ? z0 / dz : .greatestFiniteMagnitude)
            let s: Float = min(sx, sz)
            return Vec3(dx * s, y, dz * s)
        }
        for (yy, up) in [(y1, true), (y0, false)] {
            let nrm = Vec3(0, up ? 1 : -1, 0)
            for k in 0..<seg {
                let a0: Float = Float(k) / Float(seg) * 2 * .pi, a1: Float = Float(k + 1) / Float(seg) * 2 * .pi
                let i0 = Vec3(sinf(a0) * hole, yy, cosf(a0) * hole), i1 = Vec3(sinf(a1) * hole, yy, cosf(a1) * hole)
                // split each wedge at the rectangle corners it crosses so the outline stays exact
                var outs: [Vec3] = [rect(a0, yy)]
                for c in [Vec3(x1, yy, z1), Vec3(x1, yy, z0), Vec3(x0, yy, z0), Vec3(x0, yy, z1)] {
                    var ca: Float = atan2f(c.x, c.z)
                    if ca < 0 { ca += 2 * .pi }
                    if ca > a0 && ca < a1 { outs.append(c) }
                }
                outs.append(rect(a1, yy))
                for j in 0..<(outs.count - 1) {
                    let t0: Float = Float(j) / Float(outs.count - 1), t1: Float = Float(j + 1) / Float(outs.count - 1)
                    quad(&m, simd_mix(i0, i1, Vec3(repeating: t0)), simd_mix(i0, i1, Vec3(repeating: t1)), outs[j], outs[j + 1], nrm)
                }
            }
        }
        // outer sides
        let corners = [Vec3(x0, 0, z0), Vec3(x1, 0, z0), Vec3(x1, 0, z1), Vec3(x0, 0, z1)]
        for k in 0..<4 {
            let p = corners[k], q = corners[(k + 1) % 4]
            let mid: Vec3 = (p + q) * 0.5
            let nrm: Vec3 = simd_normalize(Vec3(mid.x == x0 ? -1 : (mid.x == x1 ? 1 : 0), 0, mid.z == z0 ? -1 : (mid.z == z1 ? 1 : 0)))
            quad(&m, p + Vec3(0, y0, 0), q + Vec3(0, y0, 0), p + Vec3(0, y1, 0), q + Vec3(0, y1, 0), nrm)
        }
        // hole wall facing the axis (inside-out lathe)
        m.append(MeshBuilder.lathe([SIMD2(hole, y0), SIMD2(hole, y1)], segments: seg))
        return m
    }

    /// Concave saddle plate hugging a cylinder of `radius` (inner face on it), centred on bearing `facing` (rad,
    /// 0 = +z), spanning ±halfAngle, y0…y1.
    static func saddle(radius r: Float, thickness t: Float, halfAngle h: Float, y0: Float, y1: Float, facing f: Float) -> MeshData {
        var m = MeshData()
        let seg = 10
        for k in 0..<seg {
            let a0: Float = f - h + 2 * h * Float(k) / Float(seg), a1: Float = f - h + 2 * h * Float(k + 1) / Float(seg)
            let d0 = Vec3(sinf(a0), 0, cosf(a0)), d1 = Vec3(sinf(a1), 0, cosf(a1))
            for (rr, out) in [(r, false), (r + t, true)] {
                let nrm: Vec3 = simd_normalize(d0 + d1) * (out ? 1 : -1)
                quad(&m, d0 * rr + Vec3(0, y0, 0), d1 * rr + Vec3(0, y0, 0), d0 * rr + Vec3(0, y1, 0), d1 * rr + Vec3(0, y1, 0), nrm)
            }
            for (yy, up) in [(y1, true), (y0, false)] {
                quad(&m, d0 * r + Vec3(0, yy, 0), d1 * r + Vec3(0, yy, 0), d0 * (r + t) + Vec3(0, yy, 0), d1 * (r + t) + Vec3(0, yy, 0), Vec3(0, up ? 1 : -1, 0))
            }
        }
        return m
    }

    /// Block letters (stroke font) lying on a roof at `origin` (x along the word, letter height along z).
    static func letters(_ text: String, origin: Vec3, height H: Float) -> MeshData {
        let strokes: [Character: [(Float, Float, Float, Float)]] = [
            "S": [(0, 1, 1, 1), (0, 0.5, 1, 0.5), (0, 0, 1, 0), (0, 0.5, 0, 1), (1, 0, 1, 0.5)],
            "P": [(0, 0, 0, 1), (0, 1, 1, 1), (0, 0.5, 1, 0.5), (1, 0.5, 1, 1)],
            "A": [(0, 0, 0, 1), (1, 0, 1, 1), (0, 1, 1, 1), (0, 0.5, 1, 0.5)],
            "C": [(0, 0, 0, 1), (0, 1, 1, 1), (0, 0, 1, 0)],
            "E": [(0, 0, 0, 1), (0, 1, 1, 1), (0, 0.5, 0.8, 0.5), (0, 0, 1, 0)],
            "X": [(0, 0, 1, 1), (0, 1, 1, 0)],
        ]
        var m = MeshData()
        let w: Float = H * 0.62, gapW: Float = H * 0.28, sw: Float = H * 0.13
        var x0: Float = origin.x
        for ch in text {
            for (u0, v0, u1, v1) in strokes[ch] ?? [] {
                // v = 1 is the top of the letter, read from the south (−z is "up" on the page)
                let a = Vec3(x0 + u0 * w, origin.y, origin.z - v0 * H + H)
                let b = Vec3(x0 + u1 * w, origin.y, origin.z - v1 * H + H)
                let d: Vec3 = b - a
                let len: Float = max(simd_length(d), 1e-3)
                let ang: Float = atan2f(d.x, d.z)
                m.append(MeshBuilder.box(size: Vec3(sw, 0.02, len + sw)),
                         transform: float4x4(translation: (a + b) * 0.5 + Vec3(0, 0.01, 0)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: ang))
            }
            x0 += w + gapW
        }
        return m
    }

    /// Quad p0-p1 / p2-p3 (p0,p1 one edge, p2,p3 the opposite edge in the same order), wound to face `n`.
    static func quad(_ m: inout MeshData, _ p0: Vec3, _ p1: Vec3, _ p2: Vec3, _ p3: Vec3, _ n: Vec3) {
        let base = UInt32(m.vertices.count)
        for p in [p0, p1, p2, p3] {
            let u: Float = abs(n.x) > 0.7 ? p.z : p.x
            let v: Float = abs(n.y) > 0.7 ? p.z : p.y
            m.vertices.append(Vertex(position: Vec4(p, 1), normal: Vec4(n, 0), uv: Vec4(u, v, 0, 0)))
        }
        let geo: Vec3 = simd_cross(p1 - p0, p2 - p0)
        m.indices += simd_dot(geo, n) > 0 ? [base, base + 1, base + 2, base + 2, base + 1, base + 3]
                                          : [base, base + 2, base + 1, base + 1, base + 2, base + 3]
    }
}
