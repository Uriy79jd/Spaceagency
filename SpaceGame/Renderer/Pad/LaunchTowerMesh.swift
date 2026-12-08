// LaunchTowerMesh.swift — the integration tower ("Mechazilla") north of the plinth: a 146 m square lattice of weathered
// galvanized steel (corner columns, girders, X bracing, mid girts, plan bracing; instanced, two LODs + a far
// alpha-tested impostor), switchback stairs and an elevator inside, the crown with its boom, sheaves and hoist cables,
// the carriage riding the columns on guide rollers, the two chopsticks pivoting on the carriage (closed near the top
// of the ship), the ship QD arm and the booster QD arm on hinges at the column faces with their cryo lines, reaching
// the hull, and the gangway to the deck. Movers are built in their engaged pose; PadMotion gives their retract poses.
// Depends on: PadAssembly, LaunchPadLayout / LaunchPadMesh, LaunchMount, StackAssembly (vehicle heights / radius).

import simd
import Foundation

/// How far each mover turns / slides when retracted (applied about PadAssembly.pivots[mover]).
enum PadMotion {
    /// Bearing (rad from +z toward +x) of a horizontal direction.
    static func bearing(_ d: Vec3) -> Float { atan2f(d.x, d.z) }
    static var shipQDRetract: Float { -Float.pi / 2 - bearing(LaunchTowerMesh.shipQDDir) }       // swings west along the face
    static var boosterQDRetract: Float { Float.pi / 2 - bearing(LaunchTowerMesh.boosterQDDir) }   // swings east
    static let chopsticksOpen: Float = 0.52                                                       // ≈ 30° outward each
    static let hoodTravel: Float = 2.4                                                             // BQD hood slides back (m)
}

enum LaunchTowerMesh {
    static var zc: Float { LaunchPadLayout.towerCenter.y }
    static var half: Float { LaunchPadLayout.towerHalf }
    static let columnWidth: Float = 1.1
    static let bays = 20
    static let base: Float = 0.6                            // column feet (top of the base plates)
    static var top: Float { LaunchPadLayout.towerTop }
    static func level(_ k: Int) -> Float { base + (top - base) * Float(k) / Float(bays) }
    static var bay: Float { (top - base) / Float(bays) }
    static let impostorDistance: Float = 1_300

    // vehicle-referenced heights (TSR on the clamps)
    static var seat: Float { Float(LaunchMount.seatHeight) }
    static var shipQDY: Float { seat + Float(StackAssembly.boosterTop + StackAssembly.upperSkirt) + 3.5 }
    static let boosterQDY: Float = 72.0
    static var chopY: Float { seat + Float(StackAssembly.boosterTop + StackAssembly.upperTop + StackAssembly.adapterHeight) + 2.5 }
    static let carriageHalfH: Float = 4.0
    static var ringOff: Float { half + columnWidth / 2 + 0.5 }        // carriage ring centrelines (5.85)

    // QD hinges sit on the south column faces; the arms reach the hull straight from the hinge
    static var shipQDHinge: Vec3 { Vec3(-half, shipQDY, zc + half + columnWidth / 2 + 0.4) }
    static var boosterQDHinge: Vec3 { Vec3(half, boosterQDY, zc + half + columnWidth / 2 + 0.4) }
    static func port(_ hinge: Vec3) -> Vec3 {
        let d: Vec3 = simd_normalize(Vec3(hinge.x, 0, hinge.z))
        return d * Float(StackAssembly.radius) + Vec3(0, hinge.y, 0)
    }
    static var shipQDDir: Vec3 { simd_normalize(port(shipQDHinge) - shipQDHinge) }
    static var boosterQDDir: Vec3 { simd_normalize(port(boosterQDHinge) - boosterQDHinge) }

    static func build(_ a: inout PadAssembly) {
        buildFoundationAndLattice(&a)
        buildStairsAndElevator(&a)
        buildCrownAndCarriage(&a)
        buildChopsticks(&a)
        buildQDArm(&a, name: "shipQD", hinge: shipQDHinge, mover: .shipQD)
        buildQDArm(&a, name: "boosterQD", hinge: boosterQDHinge, mover: .boosterQD)
        buildGangway(&a)
    }

    static func corner(_ i: Int) -> SIMD2<Float> {
        let s: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        return SIMD2(s[i].0 * half, zc + s[i].1 * half)
    }

    // MARK: foundation + lattice

    static func buildFoundationAndLattice(_ a: inout PadAssembly) {
        a.add("tower.foundation", on: [.ground], .apron, PadAssembly.box(Vec3(-8.5, -1.5, zc - 8.5), Vec3(8.5, 0.35, zc + 8.5)))
        var plates: [String] = []
        for i in 0..<4 {
            let c = corner(i)
            let n = "tower.basePlate.\(i)"
            a.add(n, on: [.piece("tower.foundation")], .darkSteel, PadAssembly.box(Vec3(c.x - 1.1, 0.35, c.y - 1.1), Vec3(c.x + 1.1, base, c.y + 1.1)))
            plates.append(n)
            // anchor bolts around each plate
            var bolts = MeshData()
            for (bx, bz) in [(Float(-0.85), Float(-0.85)), (0.85, -0.85), (-0.85, 0.85), (0.85, 0.85), (0, -0.85), (0, 0.85), (-0.85, 0), (0.85, 0)] {
                bolts.append(PadAssembly.cylinder(base: Vec3(c.x + bx, base, c.y + bz), radius: 0.07, height: 0.22, segments: 8))
            }
            a.add(n + ".bolts", on: [.piece(n)], .boltSteel, bolts, shadow: false)
        }
        var cols = PadInstanceGroup(name: "tower.columns", mat: .galvanized, lod0: PadAssembly.unitBox(), lod1: PadAssembly.unitBox())
        var girders = PadInstanceGroup(name: "tower.girders", mat: .galvanized, lod0: PadAssembly.unitIBeam(), lod1: PadAssembly.unitBox())
        var braces = PadInstanceGroup(name: "tower.braces", mat: .galvanized, lod0: PadAssembly.unitIBeam(), lod1: PadAssembly.unitBox())
        cols.supportGroups = ["tower.columns", "tower.girders"]; cols.supportPieces = plates
        girders.supportGroups = ["tower.columns", "tower.girders"]
        braces.supportGroups = ["tower.columns", "tower.girders"]
        for g in [0, 1, 2] {
            let far: Float = impostorDistance
            if g == 0 { cols.lodFar = far } else if g == 1 { girders.lodFar = far } else { braces.lodFar = far }
        }
        for i in 0..<4 {
            let c = corner(i)
            for k in 0..<bays {
                cols.instances.append(PadAssembly.member(Vec3(c.x, level(k), c.y), Vec3(c.x, level(k + 1), c.y), width: columnWidth))
            }
        }
        let center = Vec3(0, 0, zc)
        for f in 0..<4 {
            let c0 = corner(f), c1 = corner((f + 1) % 4)
            let mid2: SIMD2<Float> = (c0 + c1) * 0.5
            let outward: Vec3 = simd_normalize(Vec3(mid2.x, 0, mid2.y) - center)
            for k in 0...bays {
                let y = level(k)
                girders.instances.append(PadAssembly.member(Vec3(c0.x, y, c0.y), Vec3(c1.x, y, c1.y), width: 0.6, webToward: Vec3(0, 1, 0)))
                if k == bays { continue }
                let y1 = level(k + 1), ym: Float = (y + y1) * 0.5
                braces.instances.append(PadAssembly.member(Vec3(c0.x, y, c0.y), Vec3(c1.x, y1, c1.y), width: 0.42, webToward: outward))
                braces.instances.append(PadAssembly.member(Vec3(c1.x, y, c1.y), Vec3(c0.x, y1, c0.y), width: 0.42, webToward: outward))
                girders.instances.append(PadAssembly.member(Vec3(c0.x, ym, c0.y), Vec3(c1.x, ym, c1.y), width: 0.45, webToward: Vec3(0, 1, 0)))
            }
        }
        // plan bracing at every level on the east half (the stairs fill the west half)
        for k in 1...bays {
            let y = level(k)
            girders.instances.append(PadAssembly.member(Vec3(0, y, zc - half), Vec3(half, y, zc), width: 0.36, webToward: Vec3(0, 1, 0)))
            girders.instances.append(PadAssembly.member(Vec3(half, y, zc), Vec3(0, y, zc + half), width: 0.36, webToward: Vec3(0, 1, 0)))
        }
        a.groups.append(cols)
        a.groups.append(girders)
        a.groups.append(braces)
        // far impostor: the four faces as alpha-tested lattice quads (uv in metres across / up the face)
        var imp = MeshData()
        let ho: Float = half + 0.3
        for f in 0..<4 {
            let s: [(Float, Float, Float, Float)] = [(-ho, -ho, ho, -ho), (ho, -ho, ho, ho), (ho, ho, -ho, ho), (-ho, ho, -ho, -ho)]
            let (x0, z0, x1, z1) = s[f]
            let p0 = Vec3(x0, 0.35, zc + z0), p1 = Vec3(x1, 0.35, zc + z1)
            let p2 = Vec3(x0, top, zc + z0), p3 = Vec3(x1, top, zc + z1)
            let mid: Vec3 = (p0 + p1) * 0.5
            let nrm: Vec3 = simd_normalize(Vec3(mid.x, 0, mid.z - zc))
            let base0 = UInt32(imp.vertices.count)
            let w: Float = 2 * ho
            for (p, u, v) in [(p0, Float(0), Float(0.35)), (p1, w, 0.35), (p2, 0, top), (p3, w, top)] {
                imp.vertices.append(Vertex(position: Vec4(p, 1), normal: Vec4(nrm, 0), uv: Vec4(u, v, w, bay)))
            }
            let geo: Vec3 = simd_cross(p1 - p0, p2 - p0)
            imp.indices += simd_dot(geo, nrm) > 0 ? [base0, base0 + 1, base0 + 2, base0 + 2, base0 + 1, base0 + 3]
                                                  : [base0, base0 + 2, base0 + 1, base0 + 1, base0 + 2, base0 + 3]
        }
        var p = PadPiece(name: "tower.impostor", support: [.piece("tower.foundation")], mat: .galvanized, data: imp)
        p.castsShadow = false
        a.pieces.append(p)
    }

    // MARK: stairs + elevator

    static func buildStairsAndElevator(_ a: inout PadAssembly) {
        let rise: Float = bay / 2
        let zN: Float = zc - half + 0.3, zS: Float = zc + half - 0.2       // landing outer edges (on the face girders / mid girts)
        let zRunN: Float = zc - 2.6, zRunS: Float = zc + 2.6
        let xA0: Float = -half + 0.45, xA1: Float = -2.45, xB0: Float = -2.35, xB1: Float = -0.6
        var landings: [String] = []
        var stringers = PadInstanceGroup(name: "tower.stringers", mat: .galvanized, lod0: PadAssembly.unitIBeam(), lod1: PadAssembly.unitBox())
        var treads = PadInstanceGroup(name: "tower.treads", mat: .grating, lod0: PadAssembly.unitBox(), lod1: PadAssembly.unitBox())
        stringers.lodNear = 120; stringers.lodFar = 600
        treads.lodNear = 80; treads.lodFar = 260; treads.castsShadow = false
        treads.supportGroups = ["tower.stringers"]
        for k in 0..<bays {
            let y0 = level(k), ym: Float = y0 + rise, y1 = level(k + 1)
            // landing at the north face (level k) and at the south face (mid girt), grating on the girders
            let nName = "tower.landing.n.\(k)", sName = "tower.landing.s.\(k)"
            let yN: Float = k == 0 ? base : y0
            a.add(nName, on: [], .grating, PadAssembly.box(Vec3(xA0, yN - 0.1, zN), Vec3(xB1, yN, zRunN)),
                  anchors: [Vec3(xA0, yN - 0.05, zc - half + 0.3), Vec3(xB1, yN - 0.05, zc - half + 0.3)], anchorGroups: ["tower.girders"])
            a.add(sName, on: [], .grating, PadAssembly.box(Vec3(xA0, ym - 0.1, zRunS), Vec3(xB1, ym, zS)),
                  anchors: [Vec3(xA0, ym - 0.05, zS), Vec3(xB1, ym - 0.05, zS)], anchorGroups: ["tower.girders"])
            landings += [nName, sName]
            // flight A (west) up north→south, flight B (east) south→north to the next level
            for (x0, x1, ya, yb, za, zb) in [(xA0, xA1, yN, ym, zRunN, zRunS), (xB0, xB1, ym, y1, zRunS, zRunN)] {
                for x in [x0 + 0.12, x1 - 0.12] {
                    stringers.instances.append(PadAssembly.member(Vec3(x, ya - 0.1, za), Vec3(x, yb - 0.1, zb), width: 0.24, webToward: Vec3(1, 0, 0)))
                }
                let nSteps = Int(((yb - ya) / 0.2).rounded())
                for s in 1..<nSteps {
                    let t: Float = Float(s) / Float(nSteps)
                    let y: Float = ya + (yb - ya) * t - 0.1
                    let z: Float = za + (zb - za) * t
                    treads.instances.append(PadAssembly.member(Vec3(x0 + 0.12, y, z), Vec3(x1 - 0.12, y, z), width: 0.05, depth: 0.28))
                }
            }
        }
        // top landing under the crown (the last flight arrives here)
        let yT = level(bays)
        a.add("tower.landing.n.\(bays)", on: [], .grating, PadAssembly.box(Vec3(xA0, yT - 0.1, zN), Vec3(xB1, yT, zRunN)),
              anchors: [Vec3(xA0, yT - 0.05, zc - half + 0.3), Vec3(xB1, yT - 0.05, zc - half + 0.3)], anchorGroups: ["tower.girders"])
        landings.append("tower.landing.n.\(bays)")
        stringers.supportPieces = landings
        a.groups.append(stringers)
        a.groups.append(treads)
        // elevator: four guide posts tied to the east face every level, a cab part-way up
        var elev = PadInstanceGroup(name: "tower.elevator", mat: .galvanized, lod0: PadAssembly.unitIBeam(), lod1: PadAssembly.unitBox())
        elev.supportGroups = ["tower.elevator", "tower.girders"]
        elev.supportPieces = ["tower.foundation"]
        elev.lodNear = 150; elev.lodFar = 700
        let ex0: Float = 1.2, ex1: Float = 3.6, ez: Float = 1.4
        for x in [ex0, ex1] {
            for zs in [Float(-1), 1] {
                var yPrev: Float = 0.35
                for k in 1...bays {
                    elev.instances.append(PadAssembly.member(Vec3(x, yPrev, zc + zs * ez), Vec3(x, level(k), zc + zs * ez), width: 0.3))
                    yPrev = level(k)
                }
            }
        }
        for k in 1...bays {
            let y = level(k)
            for zs in [Float(-1), 1] {
                elev.instances.append(PadAssembly.member(Vec3(ex1, y, zc + zs * ez), Vec3(half, y, zc + zs * ez), width: 0.25))
                elev.instances.append(PadAssembly.member(Vec3(ex0, y, zc + zs * ez), Vec3(ex1, y, zc + zs * ez), width: 0.25))
            }
        }
        a.groups.append(elev)
        a.add("tower.elevatorCab", on: [], .houseWhite, PadAssembly.box(Vec3(ex0, 40.0, zc - ez), Vec3(ex1, 43.0, zc + ez)),
              anchors: [Vec3(ex0, 41.5, zc - ez), Vec3(ex1, 41.5, zc + ez)], anchorGroups: ["tower.elevator"])
    }

    // MARK: crown + carriage

    static func buildCrownAndCarriage(_ a: inout PadAssembly) {
        let ho: Float = half + 0.8
        a.add("tower.crownDeck", on: [], .grating, PadAssembly.box(Vec3(-ho, top, zc - ho), Vec3(ho, top + 0.5, zc + ho)),
              anchors: [Vec3(-half, top, zc - half), Vec3(half, top, zc + half)], anchorGroups: ["tower.columns"])
        // boom cantilevered south over the carriage, sheave housings, sheaves, hoist cables, beacon
        let boomY: Float = top + 0.5
        var boom = MeshData()
        for x in [Float(-2.4), 2.4] { boom.append(PadAssembly.box(Vec3(x - 0.4, boomY, zc - 4), Vec3(x + 0.4, boomY + 1.4, zc + ringOff + 1.2))) }
        boom.append(PadAssembly.box(Vec3(-2.8, boomY + 1.4, zc + ringOff - 0.8), Vec3(2.8, boomY + 1.9, zc + ringOff + 1.2)))
        a.add("tower.boom", on: [.piece("tower.crownDeck")], .galvanized, boom)
        var sheaves = MeshData()
        for x in [Float(-1.6), 1.6] {
            sheaves.append(PadAssembly.rod(Vec3(x - 0.25, boomY + 0.7, zc + ringOff), Vec3(x + 0.25, boomY + 0.7, zc + ringOff), radius: 1.0, segments: 32))
        }
        a.add("tower.sheaves", on: [.piece("tower.boom")], .darkSteel, sheaves)
        let cTop: Float = chopY + carriageHalfH
        for x in [Float(-1.6), 1.6] {
            a.add("tower.cable.\(x > 0 ? "e" : "w")", on: [.piece("tower.sheaves"), .piece("carriage.top")], .darkSteel,
                  PadAssembly.rod(Vec3(x, boomY + 0.7 - 1.0, zc + ringOff), Vec3(x, cTop + 0.4, zc + ringOff), radius: 0.05, segments: 6),
                  shadow: false, anchors: [Vec3(x, boomY - 0.3, zc + ringOff), Vec3(x, cTop + 0.4, zc + ringOff)])
        }
        var beacon = MeshData()
        beacon.append(PadAssembly.cylinder(base: Vec3(0, top + 0.5, zc - 3.5), radius: 0.25, height: 0.5, segments: 12))
        a.add("tower.beacon", on: [.piece("tower.crownDeck")], .lamp, beacon, shadow: false)

        // carriage: two square rings (top / bottom) around the tower, corner posts, X bracing, guide rollers
        let r = ringOff, w: Float = 0.9
        let cy0: Float = chopY - carriageHalfH, cy1: Float = cTop
        var ringTop = MeshData(), ringBot = MeshData(), frame = MeshData()
        for (y, dst) in [(cy1, 0), (cy0, 1)] {
            var m = MeshData()
            m.append(PadAssembly.box(Vec3(-r - w / 2, y - w / 2, zc - r - w / 2), Vec3(r + w / 2, y + w / 2, zc - r + w / 2)))
            m.append(PadAssembly.box(Vec3(-r - w / 2, y - w / 2, zc + r - w / 2), Vec3(r + w / 2, y + w / 2, zc + r + w / 2)))
            m.append(PadAssembly.box(Vec3(-r - w / 2, y - w / 2, zc - r), Vec3(-r + w / 2, y + w / 2, zc + r)))
            m.append(PadAssembly.box(Vec3(r - w / 2, y - w / 2, zc - r), Vec3(r + w / 2, y + w / 2, zc + r)))
            if dst == 0 { ringTop = m } else { ringBot = m }
        }
        for (x, z) in [(-r, -r), (r, -r), (r, r), (-r, r)] {
            frame.append(PadAssembly.box(Vec3(x - w / 2, cy0, zc + z - w / 2), Vec3(x + w / 2, cy1, zc + z + w / 2)))
        }
        for (p0, p1) in [(Vec3(-r, cy0, zc + r), Vec3(r, cy1, zc + r)), (Vec3(r, cy0, zc + r), Vec3(-r, cy1, zc + r)),
                         (Vec3(-r, cy0, zc - r), Vec3(r, cy1, zc - r)), (Vec3(r, cy0, zc - r), Vec3(-r, cy1, zc - r)),
                         (Vec3(r, cy0, zc - r), Vec3(r, cy1, zc + r)), (Vec3(-r, cy0, zc - r), Vec3(-r, cy1, zc + r))] {
            frame.append(MeshBuilder.beam(from: p0, to: p1, width: 0.45))
        }
        a.add("carriage.top", on: [.piece("carriage.frame")], .paintedArm, ringTop)
        a.add("carriage.bottom", on: [.piece("carriage.frame")], .paintedArm, ringBot)
        a.add("carriage.frame", on: [.piece("carriage.top")], .paintedArm, frame)
        // guide rollers between the rings and each column's two outer faces (top and bottom ring)
        let cf: Float = half + columnWidth / 2
        for i in 0..<4 {
            let c = corner(i)
            let sx: Float = c.x > 0 ? 1 : -1, sz: Float = c.y > zc ? 1 : -1
            for y in [cy0, cy1] {
                // on the z face
                let zf: Float = zc + sz * cf
                a.add("carriage.roller.z.\(i).\(y > chopY ? "t" : "b")", on: [], .rubber,
                      PadAssembly.box(Vec3(c.x - 0.4, y - 0.4, min(zf, zf + sz * 0.1)), Vec3(c.x + 0.4, y + 0.4, max(zf, zf + sz * 0.1))),
                      anchors: [Vec3(c.x, y, zf)], anchorGroups: ["tower.columns"])
                let xf: Float = sx * cf
                a.add("carriage.roller.x.\(i).\(y > chopY ? "t" : "b")", on: [], .rubber,
                      PadAssembly.box(Vec3(min(xf, xf + sx * 0.1), y - 0.4, c.y - 0.4), Vec3(max(xf, xf + sx * 0.1), y + 0.4, c.y + 0.4)),
                      anchors: [Vec3(xf, y, c.y)], anchorGroups: ["tower.columns"])
            }
        }
        // the rollers' outer faces bear on the rings: checked as pieces against the ring bounds too
        for i in a.pieces.indices where a.pieces[i].name.hasPrefix("carriage.roller") {
            a.pieces[i].support = [.piece("carriage.top"), .piece("carriage.bottom")]
        }
    }

    // MARK: chopsticks

    static func buildChopsticks(_ a: inout PadAssembly) {
        let r = ringOff
        let cy0: Float = chopY - carriageHalfH, cy1: Float = chopY + carriageHalfH
        let gap: Float = 0.45                                       // closed: inner chord this far off the hull
        for side in [Float(-1), 1] {
            let pivot = Vec3(side * r, chopY, zc + r)
            let drumName = "chop.pivot.\(side > 0 ? "e" : "w")"
            a.add(drumName, on: [.piece("carriage.frame"), .piece("carriage.top")], .darkSteel,
                  PadAssembly.cylinder(base: Vec3(pivot.x, cy0 - 0.4, pivot.z), radius: 1.0, height: cy1 - cy0 + 0.8, segments: 28))
            // engaged pose: closed around the fairing, inner face `gap` off the hull at the vehicle axis station
            let width: Float = 1.6, H: Float = 3.4
            let target = Vec3(side * (Float(StackAssembly.radius) + gap + width / 2), chopY, 0)
            let d: Vec3 = simd_normalize(Vec3(target.x - pivot.x, 0, target.z - pivot.z))
            let lat: Vec3 = simd_normalize(simd_cross(Vec3(0, 1, 0), d))
            let L: Float = simd_length(Vec3(target.x - pivot.x, 0, target.z - pivot.z)) + 8.5
            var arm = MeshData()
            let root: Vec3 = pivot + d * 0.8
            let nPanel = 11
            func node(_ t: Float, _ sl: Float, _ sv: Float) -> Vec3 {
                let taper: Float = 1 - 0.25 * t
                return root + d * ((L - 0.8) * t) + lat * (sl * width / 2 * taper) + Vec3(0, sv * H / 2 * taper, 0)
            }
            for (sl, sv) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
                arm.append(MeshBuilder.beam(from: node(0, sl, sv), to: node(1, sl, sv), width: 0.42))
            }
            for k in 0...nPanel {
                let t: Float = Float(k) / Float(nPanel)
                for (p, q) in [(node(t, -1, -1), node(t, -1, 1)), (node(t, 1, -1), node(t, 1, 1)), (node(t, -1, 1), node(t, 1, 1)), (node(t, -1, -1), node(t, 1, -1))] {
                    arm.append(MeshBuilder.beam(from: p, to: q, width: 0.28))
                }
                if k < nPanel {
                    let t1: Float = Float(k + 1) / Float(nPanel)
                    let flip: Float = k % 2 == 0 ? 1 : -1
                    arm.append(MeshBuilder.beam(from: node(t, -1, -flip), to: node(t1, -1, flip), width: 0.22))
                    arm.append(MeshBuilder.beam(from: node(t, 1, -flip), to: node(t1, 1, flip), width: 0.22))
                    arm.append(MeshBuilder.beam(from: node(t, -1, 1), to: node(t1, 1, 1), width: 0.2))
                }
            }
            // root knuckle wrapping the drum
            arm.append(PadAssembly.box(at: pivot + d * 0.9, size: Vec3(width + 0.6, H + 0.4, 2.0), yaw: PadMotion.bearing(d)))
            let mover: PadMover = side > 0 ? .chopstickEast : .chopstickWest
            let armName = "chop.arm.\(side > 0 ? "e" : "w")"
            a.add(armName, on: [.piece(drumName)], .paintedArm, arm, mover: mover)
            // catch rail along the inner top chord + its pads
            var rail = MeshData()
            rail.append(MeshBuilder.beam(from: node(0.35, -side, 1) + Vec3(0, 0.3, 0), to: node(0.98, -side, 1) + Vec3(0, 0.3, 0), width: 0.36))
            a.add(armName + ".catchRail", on: [.piece(armName)], .rail, rail, mover: mover)
            a.pivots[mover] = (pivot, Vec3(0, 1, 0))
        }
    }

    // MARK: QD arms

    static func buildQDArm(_ a: inout PadAssembly, name: String, hinge: Vec3, mover: PadMover) {
        let hingeName = name + ".hinge"
        let cf: Float = half + columnWidth / 2
        a.add(hingeName, on: [], .darkSteel, PadAssembly.cylinder(base: hinge - Vec3(0, 2.4, 0), radius: 0.4, height: 4.8, segments: 20),
              anchors: [Vec3(hinge.x, hinge.y, zc + cf)], anchorGroups: ["tower.columns"])
        let prt = port(hinge)
        let d: Vec3 = simd_normalize(prt - hinge)
        let lat: Vec3 = simd_normalize(simd_cross(Vec3(0, 1, 0), d))
        let H: Float = 2.2, W: Float = 1.5
        let L: Float = simd_length(prt - hinge) - 0.18 - 0.6                // up to the back of the saddle's carrier block
        var arm = MeshData()
        func node(_ t: Float, _ sl: Float, _ sv: Float) -> Vec3 { hinge + d * (0.3 + L * t) + lat * (sl * W / 2) + Vec3(0, sv * H / 2, 0) }
        for (sl, sv) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { arm.append(MeshBuilder.beam(from: node(0, sl, sv), to: node(1, sl, sv), width: 0.3)) }
        let nPanel = 8
        for k in 0...nPanel {
            let t: Float = Float(k) / Float(nPanel)
            for (p, q) in [(node(t, -1, -1), node(t, -1, 1)), (node(t, 1, -1), node(t, 1, 1)), (node(t, -1, 1), node(t, 1, 1)), (node(t, -1, -1), node(t, 1, -1))] {
                arm.append(MeshBuilder.beam(from: p, to: q, width: 0.2))
            }
            if k < nPanel {
                let t1: Float = Float(k + 1) / Float(nPanel)
                let flip: Float = k % 2 == 0 ? 1 : -1
                arm.append(MeshBuilder.beam(from: node(t, -1, -flip), to: node(t1, -1, flip), width: 0.16))
                arm.append(MeshBuilder.beam(from: node(t, 1, -flip), to: node(t1, 1, flip), width: 0.16))
            }
        }
        arm.append(PadAssembly.box(at: hinge + d * 0.35, size: Vec3(W + 0.3, H + 0.3, 1.1), yaw: PadMotion.bearing(d)))   // hinge knuckle
        a.add(name + ".arm", on: [.piece(hingeName)], .paintedArm, arm, mover: mover)
        // carrier block + saddle plate hugging the hull at the port (umbilical plate)
        let carrierEnd: Vec3 = prt + simd_normalize(Vec3(prt.x, 0, prt.z)) * 0.18
        a.add(name + ".carrier", on: [.piece(name + ".arm")], .houseWhite,
              PadAssembly.box(at: carrierEnd - d * 0.5, size: Vec3(1.6, 1.9, 1.0), yaw: PadMotion.bearing(d)), mover: mover)
        let facing: Float = PadMotion.bearing(Vec3(prt.x, 0, prt.z))
        a.add(name + ".saddle", on: [.vehicle], .darkSteel,
              LaunchPadMesh.saddle(radius: Float(StackAssembly.radius), thickness: 0.18, halfAngle: 0.28, y0: hinge.y - 0.85, y1: hinge.y + 0.85, facing: facing),
              mover: mover, anchors: [prt])
        // cryo lines (frosted) + a black hose bundle from the tower column along the arm into the carrier
        var cryo = MeshData(), hose = MeshData()
        for (sl, r, dy) in [(Float(-1), Float(0.2), Float(0.35)), (-1, 0.15, -0.25)] {
            let p0 = Vec3(hinge.x, hinge.y + dy, hinge.z)
            let p1: Vec3 = node(0.05, sl * 1.3, 0) + Vec3(0, dy, 0)
            let p2: Vec3 = node(0.95, sl * 1.3, 0) + Vec3(0, dy, 0)
            let p3: Vec3 = carrierEnd - d * 0.5 + lat * (sl * 0.6) + Vec3(0, dy, 0)
            cryo.append(MeshBuilder.tube(points: [p0, p1, p2, p3], radius: r, radialSegments: 12, samplesPerSpan: 10))
        }
        hose.append(MeshBuilder.tube(points: [Vec3(hinge.x, hinge.y - 0.6, hinge.z), node(0.05, 1.25, -0.6), node(0.95, 1.25, -0.6),
                                              carrierEnd - d * 0.5 + lat * 0.6 + Vec3(0, -0.6, 0)], radius: 0.12, radialSegments: 10, samplesPerSpan: 10))
        // the lines leave the tower through the hinge axis, so they stay attached while the arm swings
        let ends: [Vec3] = [Vec3(hinge.x, hinge.y + 0.35, hinge.z), Vec3(hinge.x, hinge.y - 0.25, hinge.z), carrierEnd - d * 0.5]
        a.add(name + ".cryoLines", on: [.piece(name + ".carrier"), .piece(hingeName)], .frost, cryo, mover: mover, anchors: ends)
        a.add(name + ".hoses", on: [.piece(name + ".carrier"), .piece(hingeName)], .hose, hose, mover: mover,
              anchors: [Vec3(hinge.x, hinge.y - 0.6, hinge.z), carrierEnd - d * 0.5])
        a.pivots[mover] = (hinge, Vec3(0, 1, 0))
    }

    // MARK: gangway (tower → deck)

    static func buildGangway(_ a: inout PadAssembly) {
        let y0 = level(2), y1 = Float(LaunchMount.deckTop)
        let z0: Float = zc + half, z1: Float = -Float(LaunchMount.plinthHalf)
        let p0 = Vec3(0, y0 + 0.15, z0), p1 = Vec3(0, y1 + 0.075, z1 + 0.3)
        let d: Vec3 = p1 - p0
        let len: Float = simd_length(d)
        let pitch: Float = atan2f(d.y, d.z)
        var deck = MeshData()
        deck.append(MeshBuilder.box(size: Vec3(2.4, 0.15, len)),
                    transform: float4x4(translation: (p0 + p1) * 0.5) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: -pitch))
        a.add("gangway.deck", on: [.piece("deck.plate")], .grating, deck, anchors: [Vec3(0, y0, z0)], anchorGroups: ["tower.girders"])
        var rails = MeshData()
        for x in [Float(-1.15), 1.15] {
            rails.append(PadAssembly.rod(p0 + Vec3(x, 1.05, 0), p1 + Vec3(x, 1.05, 0), radius: 0.03, segments: 6))
            for t in stride(from: Float(0), through: 1, by: 0.25) {
                let q: Vec3 = p0 + d * t + Vec3(x, 0, 0)
                rails.append(PadAssembly.rod(q, q + Vec3(0, 1.05, 0), radius: 0.03, segments: 6))
            }
        }
        a.add("gangway.rails", on: [.piece("gangway.deck")], .rail, rails)
    }
}
