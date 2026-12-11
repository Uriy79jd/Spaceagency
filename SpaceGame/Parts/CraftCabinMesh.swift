// CraftCabinMesh.swift — crew cabin (pressurised, white interior: decks, central ladder, launch seats and consoles,
// sleeping quarters, lockers and galley, light strips, hatches) and the cut-away views of cabins and tanks the
// builder shows (CraftMesh.cutawayHalf: the +Z half of the shell is removed so the inside shows).

import simd
import Foundation

extension CraftMesh {
    /// `half` value for the builder's cut-away view (parts with an inside: tanks, crew cabins).
    static let cutawayHalf = 9
    static func hasCutaway(_ kind: CraftPartKind) -> Bool { kind == .tank || kind == .crewCabin }

    static let cabinWhite = Material(baseColor: Vec3(0.90, 0.90, 0.88), metallic: 0.0, roughness: 0.3, kind: .paint)
    static let cabinGrey = Material(baseColor: Vec3(0.55, 0.56, 0.57), metallic: 0.0, roughness: 0.5, kind: .standard)
    static let cabinFloor = Material(baseColor: Vec3(0.30, 0.31, 0.33), metallic: 0.2, roughness: 0.55, kind: .standard)
    static let cushion = Material(baseColor: Vec3(0.10, 0.12, 0.16), metallic: 0.0, roughness: 0.85, kind: .standard)
    static let fabric = Material(baseColor: Vec3(0.62, 0.66, 0.72), metallic: 0.0, roughness: 0.9, kind: .standard)
    static let stripLight = Material(baseColor: Vec3(0.95, 0.95, 0.95), metallic: 0, roughness: 0.4, kind: .emissive, emissive: Vec3(7, 6.9, 6.6))
    static let screenGlow = Material(baseColor: Vec3(0.1, 0.2, 0.3), metallic: 0, roughness: 0.2, kind: .emissive, emissive: Vec3(0.9, 1.9, 3.2))
    static let tankInside = Material(baseColor: Vec3(0.55, 0.55, 0.54), metallic: 1.0, roughness: 0.35, kind: .brushed)

    /// Keep only the triangles on the −Z side (cut-away: the +Z half is removed).
    static func cut(_ m: MeshData, margin: Float = 0.0) -> MeshData {
        var out = m
        out.indices.removeAll(keepingCapacity: true)
        var i = 0
        while i + 2 < m.indices.count {
            let a = m.indices[i], b = m.indices[i + 1], c = m.indices[i + 2]
            let z = m.vertices[Int(a)].position.z + m.vertices[Int(b)].position.z + m.vertices[Int(c)].position.z
            if z / 3 <= margin { out.indices += [a, b, c] }
            i += 3
        }
        return out
    }

    /// Transform placing furniture against the wall at `angle` (its local +X toward the wall, −X facing the axis).
    private static func wall(_ angle: Float, _ dist: Float, _ y: Float) -> float4x4 {
        float4x4(translation: Vec3(cosf(angle) * dist, y, sinf(angle) * dist)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: -angle)
    }

    // MARK: crew cabin

    static func crewCabin(_ p: CraftPart, cutaway: Bool) -> [MeshPart] {
        let r = Float(max(p.radius, 0.8)), H = Float(max(p.height, 2.2))
        let ri = r - 0.09                                             // inner wall (pressure shell + MMOD + insulation)
        let domeH = min(r * 0.35, H * 0.22)
        let Hb = H - domeH
        let segs = max(48, min(112, Int(r * 22)))
        var skin = MeshData(), seams = MeshData(), port = MeshData()
        var wallIn = MeshData(), floors = MeshData(), ribs = MeshData(), lights = MeshData(), rails = MeshData()
        var white = MeshData(), grey = MeshData(), cush = MeshData(), cloth = MeshData(), screens = MeshData(), ladder = MeshData()
        // —— outside: white barrel and dome, panel seams, docking port, outer hatch
        var prof: [SIMD2<Float>] = []
        for i in 0...10 {
            let t = Float(i) / 10
            prof.append(SIMD2(r * sinf(t * .pi / 2), Hb + domeH * cosf(t * .pi / 2)))
        }
        prof += [SIMD2(r, 0.05), SIMD2(r - 0.03, 0)]
        skin.append(MeshBuilder.lathe(prof, segments: segs))
        skin.append(MeshBuilder.lathe([SIMD2(r - 0.03, 0), SIMD2(0, 0)], segments: segs))
        var y: Float = 1.25
        while y < Hb - 0.3 {
            seams.append(MeshBuilder.lathe([SIMD2(r + 0.008, y + 0.025), SIMD2(r + 0.008, y - 0.025)], segments: segs))
            y += 1.25
        }
        let pr: Float = min(0.85, r * 0.45)
        port.append(MeshBuilder.lathe([SIMD2(pr * 0.7, H + 0.32), SIMD2(pr, H + 0.3), SIMD2(pr, H - 0.05)], segments: 40))
        port.append(MeshBuilder.lathe([SIMD2(0, H + 0.3), SIMD2(pr * 0.7, H + 0.3)], segments: 40))
        for k in 0..<3 {
            let a = Float(k) / 3 * 2 * .pi
            port.append(plate(Vec3(cosf(a) * pr * 0.85, H + 0.28, sinf(a) * pr * 0.85), Vec3(cosf(a) * pr * 0.55, H + 0.62, sinf(a) * pr * 0.55),
                              width: pr * 0.5, thickness: 0.04, up: Vec3(-sinf(a), 0, cosf(a))))
        }
        // outer side hatch (θ = 0, deck 0): frame ring and handle
        let toX = float4x4(rotationAxis: Vec3(0, 0, 1), angle: -.pi / 2)
        let base = min(p.cabinFloorBase, Hb * 0.3)
        let hatchY: Float = base + min(1.0, Hb * 0.3)
        port.append(MeshBuilder.lathe([SIMD2(0.5, 0.05), SIMD2(0.62, 0.05), SIMD2(0.64, 0)], segments: 36),
                    transform: float4x4(translation: Vec3(r - 0.01, hatchY, 0)) * toX)
        port.append(MeshBuilder.box(size: Vec3(0.04, 0.04, 0.3)), transform: float4x4(translation: Vec3(r + 0.06, hatchY, 0)))
        // —— inside: wall (faces inward), ceiling dome, stringer ribs
        wallIn.append(MeshBuilder.lathe([SIMD2(ri, base), SIMD2(ri, Hb)], segments: segs))
        var ceil: [SIMD2<Float>] = []
        for i in 0...8 {
            let t = Float(i) / 8
            ceil.append(SIMD2(ri * cosf(t * .pi / 2), Hb + (domeH - 0.12) * sinf(t * .pi / 2)))
        }
        wallIn.append(MeshBuilder.lathe(ceil, segments: segs))
        let nRibs = max(8, Int(2 * .pi * ri / 1.1))
        for k in 0..<nRibs {
            let a = Float(k) / Float(nRibs) * 2 * .pi
            ribs.append(MeshBuilder.box(size: Vec3(0.05, Hb - base - 0.08, 0.07)), transform: wall(a, ri - 0.025, (Hb + base) / 2))
        }
        // —— decks
        let decks = p.cabinDecks
        let deckH = (Hb - base) / Float(decks)
        let hatchR: Float = min(0.5, ri * 0.3)
        let ladX: Float = hatchR * 0.55
        for k in 0..<decks {
            let y0 = base + Float(k) * deckH
            let y1 = k == decks - 1 ? Hb : y0 + deckH
            // floor (top face) with the hatch hole; underside of the deck above shows as this deck's ceiling.
            // The lowest floor is solid and closes off the equipment bay below it.
            floors.append(MeshBuilder.lathe([SIMD2(k == 0 ? 0 : hatchR, y0), SIMD2(ri, y0)], segments: segs))
            if k == 0 {
                floors.append(MeshBuilder.lathe([SIMD2(ri, y0 - 0.1), SIMD2(0, y0 - 0.1)], segments: segs))
            } else {
                floors.append(MeshBuilder.lathe([SIMD2(ri, y0 - 0.1), SIMD2(hatchR, y0 - 0.1)], segments: segs))
                floors.append(MeshBuilder.lathe([SIMD2(hatchR, y0 - 0.1), SIMD2(hatchR, y0)], segments: 40))      // hatch collar
                grey.append(MeshBuilder.torus(major: hatchR + 0.03, minor: 0.025, majorSegments: 40, minorSegments: 8),
                            transform: float4x4(translation: Vec3(0, y0 + 0.02, 0)))
            }
            // light strips under the ceiling, handrail ring
            lights.append(MeshBuilder.torus(major: ri - 0.14, minor: 0.03, majorSegments: segs, minorSegments: 6),
                          transform: float4x4(translation: Vec3(0, y1 - 0.18, 0)))
            rails.append(MeshBuilder.torus(major: ri - 0.12, minor: 0.016, majorSegments: segs, minorSegments: 6),
                         transform: float4x4(translation: Vec3(0, y0 + 1.05, 0)))
            // furniture by deck role
            let role = decks == 1 ? -1 : k % 4
            var items: [(MeshData, Material, Float, Float, Float)] = []   // mesh, material, angle, dist, y
            func add(_ m: [(MeshData, Material)], _ a: Float, _ d: Float, _ yy: Float) {
                for (mm, mat) in m { items.append((mm, mat, a, d, yy)) }
            }
            if role == 0 || role == -1 {
                // flight deck: launch seats facing the console wall (θ = π)
                let n = ri > 2 ? 4 : 2
                for s in 0..<n {
                    let off = (Float(s) - Float(n - 1) / 2) * 0.72
                    let a = atan2f(off, ri * 0.35)
                    add(seat(), a, max(0.9, ri * 0.4), y0)
                }
                add(console(width: min(2.6, ri * 1.1)), .pi, ri - 0.32, y0)
            }
            if role == 1 || (role == -1 && ri > 1.6) {
                // sleeping quarters: crew pods against the wall, curtains half drawn
                let n = role == 1 ? (ri > 2.2 ? 4 : 2) : 2
                for s in 0..<n {
                    let a = (role == -1 ? Float.pi / 2 : 0) + (Float(s) + 0.5) / Float(n) * 2 * .pi
                    add(sleepPod(height: min(2.0, y1 - y0 - 0.35)), a, ri - 0.42, y0)
                }
            }
            if role == 2 || role == -1 {
                // galley and stowage: locker banks and a small table off the ladder
                let n = role == 2 ? 5 : 2
                for s in 0..<n {
                    let a = (role == -1 ? -Float.pi / 2 : Float.pi * 0.35) + Float(s) * 0.48
                    add(lockers(rows: min(4, Int((y1 - y0 - 0.3) / 0.52))), a, ri - 0.3, y0)
                }
                if role == 2 {
                    add([(MeshBuilder.cylinder(radius: 0.45, height: 0.05, segments: 28), cabinWhite)], .pi * 1.6, ri * 0.48, y0 + 0.92)
                    add([(MeshBuilder.cylinder(radius: 0.05, height: 0.9, segments: 10), cabinGrey)], .pi * 1.6, ri * 0.48, y0 + 0.45)
                }
            }
            if decks == 2 && (role == 0 || role == 1) {
                // two-deck cabins have no galley deck: cabinets go between the seats / bunks instead
                for a in [Float.pi / 2, Float.pi * 1.5] {
                    add(lockers(rows: min(4, Int((y1 - y0 - 0.3) / 0.52))), a, ri - 0.3, y0)
                }
            }
            if role == 3 {
                // lab / stowage racks
                for s in 0..<6 {
                    add(rack(height: min(2.0, y1 - y0 - 0.3)), Float(s) / 6 * 2 * .pi + 0.3, ri - 0.36, y0)
                }
            }
            for (mm, mat, a, d, yy) in items {
                let m = wall(a, d, yy)
                let c = m * Vec4(0, 0.5, 0, 1)
                if cutaway && c.z > 0.1 { continue }                      // removed with the near half
                if mat.kind == .emissive {
                    if mat.emissive.z > mat.emissive.x * 1.5 { screens.append(mm, transform: m) } else { lights.append(mm, transform: m) }
                } else if mat.baseColor.x > 0.8 { white.append(mm, transform: m) }
                else if mat.roughness > 0.84 && mat.baseColor.x < 0.2 { cush.append(mm, transform: m) }
                else if mat.roughness > 0.84 { cloth.append(mm, transform: m) }
                else { grey.append(mm, transform: m) }
            }
        }
        // central ladder through every hatch
        let ladTop = base + Float(max(decks - 1, 0)) * deckH + 1.3
        for z in [Float(-0.2), 0.2] {
            ladder.append(MeshBuilder.box(size: Vec3(0.04, ladTop - base, 0.04)), transform: float4x4(translation: Vec3(ladX, (ladTop + base) / 2, z)))
        }
        var ry: Float = base + 0.3
        while ry < ladTop - 0.1 {
            ladder.append(MeshBuilder.box(size: Vec3(0.03, 0.03, 0.4)), transform: float4x4(translation: Vec3(ladX, ry, 0)))
            ry += 0.3
        }
        if cutaway {
            skin = cut(skin); seams = cut(seams); wallIn = cut(wallIn); floors = cut(floors)
            ribs = cut(ribs, margin: 0.05); lights = cut(lights); rails = cut(rails); port = cut(port, margin: 0.4)
        }
        return [
            MeshPart(name: "cabinSkin", data: skin, material: whitePaint),
            MeshPart(name: "cabinSeams", data: seams, material: StackMesh.weld),
            MeshPart(name: "cabinPort", data: port, material: aluminium),
            MeshPart(name: "cabinInnerWall", data: wallIn, material: cabinWhite, castsShadow: false),
            MeshPart(name: "cabinFloorInner", data: floors, material: cabinFloor, castsShadow: false),
            MeshPart(name: "cabinRibs", data: ribs, material: cabinGrey, castsShadow: false),
            MeshPart(name: "cabinLights", data: lights, material: stripLight, castsShadow: false),
            MeshPart(name: "cabinRails", data: rails, material: cabinGrey, castsShadow: false),
            MeshPart(name: "cabinFurniture", data: white, material: cabinWhite, castsShadow: false),
            MeshPart(name: "cabinFittings", data: grey, material: cabinGrey, castsShadow: false),
            MeshPart(name: "cabinCushions", data: cush, material: cushion, castsShadow: false),
            MeshPart(name: "cabinFabric", data: cloth, material: fabric, castsShadow: false),
            MeshPart(name: "cabinScreens", data: screens, material: screenGlow, castsShadow: false),
            MeshPart(name: "cabinLadder", data: ladder, material: aluminium, castsShadow: false),
        ]
    }

    // MARK: furniture (local: +X toward the wall, −X faces the cabin, y = 0 on the floor)

    /// Reclined launch seat: pedestal and strut, seat pan, back and headrest cushions, armrests, harness bar.
    private static func seat() -> [(MeshData, Material)] {
        var frame = MeshData(), pads = MeshData(), shell = MeshData()
        frame.append(MeshBuilder.box(size: Vec3(0.3, 0.32, 0.3)), transform: float4x4(translation: Vec3(0.05, 0.16, 0)))
        frame.append(plate(Vec3(0.05, 0.3, 0), Vec3(0.25, 0.75, 0), width: 0.08, thickness: 0.08, up: Vec3(0, 0, 1)))
        shell.append(MeshBuilder.box(size: Vec3(0.62, 0.08, 0.62)), transform: float4x4(translation: Vec3(-0.08, 0.42, 0)))
        shell.append(plate(Vec3(0.2, 0.45, 0), Vec3(0.48, 1.3, 0), width: 0.62, thickness: 0.08, up: Vec3(0, 0, 1)))
        pads.append(MeshBuilder.box(size: Vec3(0.56, 0.08, 0.54)), transform: float4x4(translation: Vec3(-0.08, 0.5, 0)))
        pads.append(plate(Vec3(0.14, 0.52, 0), Vec3(0.4, 1.22, 0), width: 0.54, thickness: 0.08, up: Vec3(0, 0, 1)))
        pads.append(plate(Vec3(0.42, 1.26, 0), Vec3(0.48, 1.46, 0), width: 0.3, thickness: 0.12, up: Vec3(0, 0, 1)))
        for z in [Float(-0.32), 0.32] {
            frame.append(MeshBuilder.box(size: Vec3(0.5, 0.06, 0.06)), transform: float4x4(translation: Vec3(-0.02, 0.72, z)))
            frame.append(plate(Vec3(0.3, 0.75, z), Vec3(0.45, 1.25, z * 0.6), width: 0.04, thickness: 0.04))
        }
        return [(frame, cabinGrey), (shell, cabinWhite), (pads, cushion)]
    }

    /// Console: desk on a pedestal, three angled touchscreens and a hand controller.
    private static func console(width w: Float) -> [(MeshData, Material)] {
        var desk = MeshData(), scr = MeshData(), dark = MeshData()
        desk.append(MeshBuilder.box(size: Vec3(0.5, 0.85, w)), transform: float4x4(translation: Vec3(0.05, 0.425, 0)))
        desk.append(MeshBuilder.box(size: Vec3(0.62, 0.05, w + 0.1)), transform: float4x4(translation: Vec3(-0.02, 0.87, 0)))
        let n = w > 1.6 ? 3 : 2
        for s in 0..<n {
            let z = (Float(s) - Float(n - 1) / 2) * (w / Float(n))
            dark.append(plate(Vec3(0.12, 0.95, z), Vec3(0.26, 1.55, z), width: w / Float(n) - 0.08, thickness: 0.05, up: Vec3(0, 0, 1)))
            scr.append(plate(Vec3(0.095, 0.99, z), Vec3(0.23, 1.51, z), width: w / Float(n) - 0.16, thickness: 0.012, up: Vec3(0, 0, 1)),
                       transform: float4x4(translation: Vec3(-0.02, 0, 0)))
        }
        dark.append(MeshBuilder.cylinder(radius: 0.03, height: 0.14, segments: 10), transform: float4x4(translation: Vec3(-0.2, 0.96, w * 0.42)))
        return [(desk, cabinWhite), (scr, screenGlow), (dark, Material.blackPlastic)]
    }

    /// Crew sleeping pod: white cabinet open toward the cabin, sleeping bag on the bunk, reading light, curtain.
    private static func sleepPod(height h: Float) -> [(MeshData, Material)] {
        var shell = MeshData(), bag = MeshData(), light = MeshData(), curtain = MeshData()
        let d: Float = 0.8, w: Float = 0.95
        shell.append(MeshBuilder.box(size: Vec3(0.04, h, w)), transform: float4x4(translation: Vec3(d / 2, h / 2, 0)))              // back
        for z in [-w / 2, w / 2] {
            shell.append(MeshBuilder.box(size: Vec3(d, h, 0.04)), transform: float4x4(translation: Vec3(0, h / 2, z)))             // sides
        }
        shell.append(MeshBuilder.box(size: Vec3(d, 0.04, w)), transform: float4x4(translation: Vec3(0, h, 0)))                    // roof
        shell.append(MeshBuilder.box(size: Vec3(d, 0.32, w)), transform: float4x4(translation: Vec3(0, 0.16, 0)))                 // bunk base
        bag.append(MeshBuilder.box(size: Vec3(d - 0.12, 0.16, w - 0.12)), transform: float4x4(translation: Vec3(0.02, 0.4, 0)))
        bag.append(MeshBuilder.box(size: Vec3(0.3, 0.1, w - 0.3)), transform: float4x4(translation: Vec3(0.18, 0.53, 0)))       // pillow
        light.append(MeshBuilder.box(size: Vec3(0.1, 0.03, 0.3)), transform: float4x4(translation: Vec3(0.2, h - 0.04, 0)))
        curtain.append(MeshBuilder.box(size: Vec3(0.02, h - 0.4, w * 0.45)), transform: float4x4(translation: Vec3(-d / 2, 0.32 + (h - 0.4) / 2, w * 0.26)))
        return [(shell, cabinWhite), (bag, cushion), (light, stripLight), (curtain, fabric)]
    }

    /// Locker bank: white doors with handles, rows of 0.5 m.
    private static func lockers(rows: Int) -> [(MeshData, Material)] {
        var doors = MeshData(), handles = MeshData()
        let n = max(1, rows)
        for i in 0..<n {
            let y = 0.3 + Float(i) * 0.52 + 0.25
            doors.append(MeshBuilder.box(size: Vec3(0.55, 0.5, 0.46)), transform: float4x4(translation: Vec3(0, y, 0)))
            handles.append(MeshBuilder.box(size: Vec3(0.03, 0.04, 0.2)), transform: float4x4(translation: Vec3(-0.29, y + 0.12, 0)))
        }
        doors.append(MeshBuilder.box(size: Vec3(0.55, 0.3, 0.46)), transform: float4x4(translation: Vec3(0, 0.15, 0)))
        return [(doors, cabinWhite), (handles, cabinGrey)]
    }

    /// Equipment rack: frame with stowage bags and a lit panel.
    private static func rack(height h: Float) -> [(MeshData, Material)] {
        var frame = MeshData(), bags = MeshData(), lit = MeshData()
        frame.append(MeshBuilder.box(size: Vec3(0.6, h, 0.06)), transform: float4x4(translation: Vec3(0, h / 2, -0.4)))
        frame.append(MeshBuilder.box(size: Vec3(0.6, h, 0.06)), transform: float4x4(translation: Vec3(0, h / 2, 0.4)))
        var y: Float = 0.25
        while y < h - 0.3 {
            frame.append(MeshBuilder.box(size: Vec3(0.6, 0.04, 0.8)), transform: float4x4(translation: Vec3(0, y, 0)))
            bags.append(MeshBuilder.box(size: Vec3(0.5, 0.32, 0.36)), transform: float4x4(translation: Vec3(0.02, y + 0.18, -0.18)))
            y += 0.46
        }
        lit.append(MeshBuilder.box(size: Vec3(0.02, 0.22, 0.32)), transform: float4x4(translation: Vec3(-0.3, h * 0.6, 0.18)))
        return [(frame, cabinGrey), (bags, fabric), (lit, screenGlow)]
    }

    // MARK: tank cut-away

    /// Tank with its +Z half removed: inside wall, stringers, slosh-baffle rings, the common bulkhead between the two
    /// propellants, the downcomer (oxidiser feed line through the fuel tank) and the inside of the domes.
    static func tankCutaway(_ p: CraftPart) -> [MeshPart] {
        var parts = tank(p).map { MeshPart(name: $0.name, data: cut($0.data, margin: 0.02), material: $0.material, castsShadow: $0.castsShadow) }
        let r = Float(p.radius)
        let a = Float(p.aftSkirt), h = Float(p.height)
        let ri = r - 0.015
        let segs = max(32, min(96, Int(r * 20)))
        let domeH = min(r * 0.32, h * 0.3)
        var wallIn = MeshData(), bulk = MeshData(), baffles = MeshData(), stringers = MeshData(), feed = MeshData()
        wallIn.append(MeshBuilder.lathe([SIMD2(ri, a), SIMD2(ri, a + h)], segments: segs))
        // forward and aft domes seen from inside
        var fd: [SIMD2<Float>] = [], ad: [SIMD2<Float>] = []
        for i in 0...8 {
            let t = Float(i) / 8
            fd.append(SIMD2(ri * cosf(t * .pi / 2), a + h + (domeH - 0.02) * sinf(t * .pi / 2)))
            ad.append(SIMD2(ri * cosf(t * .pi / 2), a - (domeH - 0.02) * sinf(t * .pi / 2)))
        }
        wallIn.append(MeshBuilder.lathe(fd, segments: segs))
        wallIn.append(MeshBuilder.lathe(ad, segments: segs))
        // common bulkhead (fuel above, oxidiser below), bulging down into the oxidiser tank
        let split: Float = p.propellant == .hydrolox ? 0.62 : 0.45   // LH2 is bulky: the fuel tank is the larger one
        let yb = a + h * split
        var cb: [SIMD2<Float>] = []
        for i in 0...10 {
            let t = Float(i) / 10
            cb.append(SIMD2(ri * sinf(t * .pi / 2), yb - domeH * cosf(t * .pi / 2)))
        }
        bulk.append(MeshBuilder.lathe(cb, segments: segs))
        bulk.append(MeshBuilder.lathe([SIMD2(ri, yb + 0.06), SIMD2(ri - 0.06, yb + 0.06), SIMD2(ri - 0.06, yb - 0.06)], segments: segs))
        // slosh baffles: annular rings every ~2.4 m in each tank
        var y = a + 1.2
        while y < a + h - 0.6 {
            if abs(y - yb) > 0.7 {
                baffles.append(MeshBuilder.lathe([SIMD2(ri - min(0.45, r * 0.12), y), SIMD2(ri, y)], segments: segs))
                baffles.append(MeshBuilder.lathe([SIMD2(ri, y - 0.03), SIMD2(ri - min(0.45, r * 0.12), y - 0.03)], segments: segs))
            }
            y += 2.4
        }
        // stringers on the inside wall
        let nS = max(12, Int(2 * .pi * ri / 0.45))
        for k in 0..<nS {
            let ang = Float(k) / Float(nS) * 2 * .pi
            stringers.append(MeshBuilder.box(size: Vec3(0.05, h - 0.1, 0.03)),
                             transform: float4x4(translation: Vec3(cosf(ang) * (ri - 0.025), a + h / 2, sinf(ang) * (ri - 0.025))) *
                                        float4x4(rotationAxis: Vec3(0, 1, 0), angle: -ang))
        }
        // downcomer: oxidiser from the forward header area down the axis through the common dome to the aft sump,
        // with support struts to the wall
        let dr = max(0.08, r * 0.07)
        feed.append(MeshBuilder.cylinder(radius: dr, height: h * 0.98, segments: 20), transform: float4x4(translation: Vec3(0, a + h * 0.49, 0)))
        var sy = yb + 2.0
        while sy < a + h - 0.5 {
            for ang in [Float.pi, Float.pi * 0.5, Float.pi * 1.5] {
                feed.append(plate(Vec3(0, sy, 0), Vec3(cosf(ang) * ri, sy, sinf(ang) * ri), width: 0.06, thickness: 0.06))
            }
            sy += 3
        }
        parts.append(MeshPart(name: "tankInnerWall", data: cut(wallIn, margin: 0.02), material: tankInside, castsShadow: false))
        parts.append(MeshPart(name: "tankBulkheadInner", data: cut(bulk, margin: 0.02), material: weld, castsShadow: false))
        parts.append(MeshPart(name: "tankBafflesInner", data: cut(baffles, margin: 0.02), material: darkSteel, castsShadow: false))
        parts.append(MeshPart(name: "tankStringers", data: cut(stringers, margin: 0.05), material: tankInside, castsShadow: false))
        parts.append(MeshPart(name: "tankDowncomer", data: cut(feed, margin: 0.2), material: Material.polishedSteel, castsShadow: false))
        return parts
    }
}
