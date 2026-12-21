// PotColliders.swift — what Pot cannot walk through beyond the launch tower and mount (Pot.swift PotWalker.solids):
// the pad surroundings (GSE tank farm, pipe rack, light poles, the perimeter fence), the McGregor test stand (legs,
// deflector curbs, deck, access tower), the Mega Bay (walls, door leaves, roof, at its current height), and the
// scrub trees, placed by a CPU copy of the tree shader's own placement (Shaders/Trees.metal treeInstance), so the
// trunk he bumps into is the one that is drawn. Pad frame = metres relative to LaunchPadSite.center, y up.
// Depends on: PotSolid / PotWalker (Pot.swift), PadSurroundsMesh / PadAssembly / LaunchPadLayout (Renderer/Pad),
// TestSiteMesh, MegaBayMesh, PlanetSurface, GameEngine.earthCentreWorld.

import Foundation
import simd

extension PotWalker {

    /// Static site structures around the pad and on the test site (pad frame).
    static let siteSolids: [PotSolid] = {
        var s: [PotSolid] = []
        func box(_ lo: Vec3, _ hi: Vec3) { s.append(.box(lo: lo.double, hi: hi.double)) }
        // GSE tank farm: slab (a step up), vertical tanks on footings, horizontal tanks on saddles, the skids
        let top = LaunchPadLayout.tankSlabTop
        let flo = LaunchPadLayout.tankFarmMin, fhi = LaunchPadLayout.tankFarmMax
        box(Vec3(flo.x, -0.4, flo.y), Vec3(fhi.x, top, fhi.y))
        for x in [Double(112), 124, 136] {
            s.append(.cylinder(x: x, z: -40, radius: 4.3, y0: Double(top), y1: Double(top) + 0.5))
            s.append(.cylinder(x: x, z: -40, radius: 3.8, y0: Double(top) + 0.5, y1: Double(top) + 28.1))
        }
        for x0 in [Float(116), 132] {
            for z in [Float(-14), -9] {
                let R: Float = 1.8, cy = top + 1.0 + R
                box(Vec3(x0 - 7.4, cy - R, z - R), Vec3(x0 + 7.4, cy + R, z + R))
                for dx in [Float(-4), 4] { box(Vec3(x0 + dx - 0.4, top, z - 1.3), Vec3(x0 + dx + 0.4, top + 1.25, z + 1.3)) }
            }
        }
        box(PadSurroundsMesh.skidMin, PadSurroundsMesh.skidMax)
        box(PadSurroundsMesh.valveMin, PadSurroundsMesh.valveMax)
        // pipe rack: H-frame posts every 6 m, the crossbars and the lines on them
        let rz = PadSurroundsMesh.rackZ, ry = PadSurroundsMesh.rackY
        var x = PadSurroundsMesh.skidMin.x - 3
        while x > PadSurroundsMesh.valveMax.x + 1 {
            let gy = PadAssembly.supportY(x, rz)
            for dz in [Float(-1.6), 1.6] { box(Vec3(x - 0.15, gy - 0.3, rz + dz - 0.15), Vec3(x + 0.15, ry, rz + dz + 0.15)) }
            x -= 6
        }
        box(Vec3(PadSurroundsMesh.valveMax.x - 0.1, ry - 0.3, rz - 1.8), Vec3(PadSurroundsMesh.skidMin.x + 0.1, ry + 0.75, rz + 1.8))
        // light poles: footing block and the tapered pole
        for p in [SIMD2<Float>(-62, -40), SIMD2(62, -40), SIMD2(-62, 40), SIMD2(62, 40), SIMD2(86, 20), SIMD2(-86, -20)] {
            let gy = PadAssembly.supportY(p.x, p.y)
            box(Vec3(p.x - 1, gy - 0.6, p.y - 1), Vec3(p.x + 1, gy + 0.6, p.y + 1))
            s.append(.cylinder(x: Double(p.x), z: Double(p.y), radius: 0.36, y0: Double(gy + 0.6), y1: Double(gy + 33)))
        }
        // perimeter fence: one thin panel per post spacing, following the ground (PadSurroundsMesh.buildFence)
        let x0: Float = -100, x1: Float = 158, z0: Float = -62, z1: Float = 54
        let corners: [SIMD2<Float>] = [SIMD2(x0, z0), SIMD2(x1, z0), SIMD2(x1, z1), SIMD2(x0, z1)]
        for e in 0..<4 {
            let p0 = corners[e], p1 = corners[(e + 1) % 4]
            let n = max(Int((simd_length(p1 - p0) / 3.0).rounded()), 1)
            for k in 0..<n {
                let a = p0 + (p1 - p0) * (Float(k) / Float(n)), b = p0 + (p1 - p0) * (Float(k + 1) / Float(n))
                let ga = PadAssembly.supportY(a.x, a.y), gb = PadAssembly.supportY(b.x, b.y)
                box(Vec3(min(a.x, b.x) - 0.05, min(ga, gb) - 0.5, min(a.y, b.y) - 0.05),
                    Vec3(max(a.x, b.x) + 0.05, max(ga, gb) + 2.45, max(a.y, b.y) + 0.05))
            }
        }
        // the McGregor test stand (world frame, the stand at the world origin): deflector curbs, legs, deck, the
        // access tower's corner posts and its mast (TestSiteMesh)
        let c = LaunchPadSite.center
        func wbox(_ lo: DVec3, _ hi: DVec3) { s.append(.box(lo: lo - c, hi: hi - c)) }
        let dh = Double(TestSiteMesh.deflectorHalf)
        wbox(DVec3(-dh - 0.6, 0, -dh - 0.6), DVec3(dh + 0.6, 0.7, -dh))
        wbox(DVec3(dh, 0, -dh), DVec3(dh + 0.6, 0.5, dh))
        wbox(DVec3(-dh - 0.6, 0, -dh), DVec3(-dh, 0.5, dh))
        let lx = Double(TestSiteMesh.legX), lz = Double(TestSiteMesh.legZ)
        let lh = Double(TestSiteMesh.legBottom + TestSiteMesh.legTop) / 4
        let mh = Double(TestSiteMesh.mountHeight)
        for sx in [-1.0, 1.0] {
            for sz in [-1.0, 1.0] { wbox(DVec3(sx * lx - lh, 0, sz * lz - lh), DVec3(sx * lx + lh, mh, sz * lz + lh)) }
        }
        wbox(DVec3(-lx - 1.6, mh, -lz - 1.5), DVec3(lx + 1.6, Double(TestSiteMesh.deckTop), lz + 1.5))
        let tx = -lx - 4.6, tw = 1.4, towerTop = Double(TestSiteMesh.deckTop) + 2
        for (px, pz) in [(tx - tw, -tw), (tx + tw, -tw), (tx + tw, tw), (tx - tw, tw)] {
            s.append(.cylinder(x: px - c.x, z: pz - c.z, radius: 0.12, y0: 0, y1: towerTop))
        }
        s.append(.cylinder(x: tx - tw - 0.6 - c.x, z: -tw - c.z, radius: 0.1, y0: 0, y1: towerTop + 8))
        return s
    }()

    /// Mega Bay height (m): it grows with the rocket being built (GameEngine sets it from the builder).
    static var bayHeight: Double = MegaBayMesh.minHeight

    /// The Mega Bay's walls, door wall, slid-open door leaves, their gantry posts and the roof (pad frame, current
    /// height), MegaBayMesh.walls / doors.
    static func baySolids() -> [PotSolid] {
        let o = MegaBayMesh.center - LaunchPadSite.center
        let hx = Double(MegaBayMesh.halfDepth), hz = Double(MegaBayMesh.halfWidth), dw = Double(MegaBayMesh.doorHalfWidth)
        let H = bayHeight, hd = Double(MegaBayMesh.headerHeight), t = 0.18
        var s: [PotSolid] = []
        func box(_ lo: DVec3, _ hi: DVec3) { s.append(.box(lo: lo + o, hi: hi + o)) }
        box(DVec3(hx - t, 0, -hz - t), DVec3(hx + t, H, hz + t))                    // back wall
        for sz in [-1.0, 1.0] {
            box(DVec3(-hx - t, 0, sz * hz - t), DVec3(hx + t, H, sz * hz + t))     // side walls
            let za = sz * dw, zb = sz * (hz + t)
            box(DVec3(-hx - t, 0, min(za, zb)), DVec3(-hx + t, H, max(za, zb)))    // door wall pieces
            let zc = sz * (dw + dw / 2 + 0.6)
            box(DVec3(-hx - 2.4, 0, zc - dw / 2), DVec3(-hx - 1.4, H - hd, zc + dw / 2))   // door leaves (open)
            for dz in [-(dw / 2 + 0.8), dw / 2 + 0.8] {
                box(DVec3(-hx - 4.35, 0, zc + dz - 0.35), DVec3(-hx - 3.65, H, zc + dz + 0.35))
            }
        }
        box(DVec3(-hx - t, H - hd, -dw), DVec3(-hx + t, H, dw))                     // header over the door
        box(DVec3(-hx - 0.3, H, -hz - 0.3), DVec3(hx + 0.3, H + 1.2, hz + 0.3))   // roof
        return s
    }

    // MARK: trees (a CPU copy of Shaders/Trees.metal treeInstance: same hashes, same cells, same tests)

    /// Tree density the renderer draws at (QualityLevel.treeDensity; set by the renderer each frame).
    static var treeDensity: Float = 0.8
    private static var treeCache: [SIMD2<Int32>: SIMD4<Double>?] = [:]
    private static var treeCacheDensity: Float = -1

    @inline(__always) private static func fr(_ x: Float) -> Float { x - floorf(x) }

    /// ShaderCommon.h hash21.
    static func hash21(_ p: SIMD2<Float>) -> Float {
        var p3 = SIMD3<Float>(fr(p.x * 0.1031), fr(p.y * 0.1031), fr(p.x * 0.1031))
        let d = simd_dot(p3, SIMD3<Float>(p3.y, p3.z, p3.x) + SIMD3<Float>(repeating: 33.33))
        p3 += SIMD3<Float>(repeating: d)
        return fr((p3.x + p3.y) * p3.z)
    }

    /// ShaderCommon.h vnoise2.
    static func vnoise2(_ p: SIMD2<Float>) -> Float {
        let i = SIMD2<Float>(floorf(p.x), floorf(p.y))
        let f = p - i
        let u = f * f * (SIMD2<Float>(repeating: 3) - 2 * f)
        let a = hash21(i), b = hash21(i + SIMD2(1, 0)), c = hash21(i + SIMD2(0, 1)), d = hash21(i + SIMD2(1, 1))
        let ab = a + (b - a) * u.x, cd = c + (d - c) * u.x
        return ab + (cd - ab) * u.y
    }

    private static func smoothf(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Trees.metal treeExcluded (world xz, the test stand at the origin).
    static func treeExcluded(_ p: SIMD2<Float>) -> Bool {
        if simd_length(p) < 85 { return true }
        if p.x > 40 && p.x < 190 && p.y > -85 && p.y < 45 { return true }
        if p.x > 0 && p.x < 70 && abs(p.y) < 20 { return true }
        if p.x > -470 && p.x < -330 && abs(p.y) < 55 { return true }
        if simd_length(p - SIMD2(-400, -300)) < 48 { return true }
        if p.x > -560 && p.x < -190 && p.y > 0 && p.y < 230 { return true }
        if abs(p.x + 400) < 9 && p.y < 0 && p.y > -300 { return true }
        return false
    }

    /// ShaderCommon.h natureSnow: how snowy the ground is (0 … 1) at this latitude (sine) and terrain height (m).
    static func natureSnow(sinLat: Double, h: Double) -> Double {
        func ss(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
        let lat = asin(min(abs(sinLat), 1)) * 180 / .pi
        let x = min(max(lat / 72, 0), 1)
        let sl = 2100 * (1 - x * x.squareRoot())
        return min(max(ss(sl - 260, sl + 160, h), ss(0.92, 0.955, abs(sinLat))), 1)
    }

    /// Trees.metal treeGroundOK on the planet height function (the shader reads it from the nature lattice).
    static func treeGroundOK(_ xz: SIMD2<Float>) -> Bool {
        let ec = GameEngine.earthCentreWorld
        let R = PlanetSurface.radius
        func sample(_ q: SIMD2<Double>) -> (y: Double, h: Float, xd: Double, padW: Float, sinLat: Double) {
            let d = q - SIMD2(ec.x, ec.z)
            let dd = simd_dot(d, d)
            let sq = (R * R + dd).squareRoot()
            let n = DVec3(d.x, R, d.y) / sq
            let nf = SIMD3<Float>(Float(n.x), Float(n.y), Float(n.z))
            let h = PlanetSurface.height(nf)
            let y = n.y * Double(h) - R * dd / (sq * (sq + R))
            return (y, h, (0.45 * n.x + 0.893 * n.z) * R, PlanetSurface.padWeight(nf), 0.43837 * n.y - 0.89879 * n.z)
        }
        let q = SIMD2<Double>(Double(xz.x), Double(xz.y))
        let s = sample(q)
        let gx = (sample(q + SIMD2(2, 0)).y - sample(q - SIMD2(2, 0)).y) / 4
        let gz = (sample(q + SIMD2(0, 2)).y - sample(q - SIMD2(0, 2)).y) / 4
        let slope = (gx * gx + gz * gz).squareRoot()
        if s.h < -0.06 || slope > 0.45 || s.h > 2800 { return false }
        if natureSnow(sinLat: s.sinLat, h: Double(s.h)) >= 0.35 { return false }     // no trees on the snowfields
        if s.padW > 0.5 { return s.xd < 212 }
        return s.h > 2.5
    }

    // MARK: rocks (Shaders/Rocks.metal rockInstance, on the CPU so the stone he stands on is the one that is drawn)

    /// The two rock layers: stones in 8 m cells, boulders in 40 m cells (Renderer draws them with these values).
    static let rockLayers: [(cell: Float, scale: Float, density: Float)] = [(8, 1, 0.9), (40, 3, 0.55)]
    private static var rockCache: [SIMD3<Int32>: SIMD4<Double>?] = [:]

    /// Ground under a world xz point as the nature lattice sees it: terrain height (m), slope, pad-plane weight.
    private static func groundForRocks(_ xz: SIMD2<Float>) -> (h: Float, slope: Double, padW: Float) {
        let ec = GameEngine.earthCentreWorld
        let R = PlanetSurface.radius
        func sample(_ q: SIMD2<Double>) -> (y: Double, h: Float, padW: Float) {
            let d = q - SIMD2(ec.x, ec.z)
            let dd = simd_dot(d, d)
            let sq = (R * R + dd).squareRoot()
            let n = DVec3(d.x, R, d.y) / sq
            let nf = SIMD3<Float>(Float(n.x), Float(n.y), Float(n.z))
            let h = PlanetSurface.height(nf)
            return (n.y * Double(h) - R * dd / (sq * (sq + R)), h, PlanetSurface.padWeight(nf))
        }
        let q = SIMD2<Double>(Double(xz.x), Double(xz.y))
        let s = sample(q)
        let gx = (sample(q + SIMD2(2, 0)).y - sample(q - SIMD2(2, 0)).y) / 4
        let gz = (sample(q + SIMD2(0, 2)).y - sample(q - SIMD2(0, 2)).y) / 4
        return (s.h, (gx * gx + gz * gz).squareRoot(), s.padW)
    }

    /// The rock of world cell `id` in layer `layer`: (world x, z, radius, crest height above the ground), or nil.
    static func earthRock(cellId id: SIMD2<Float>, layer: Int) -> SIMD4<Double>? {
        let L = rockLayers[layer]
        let cell = L.cell
        let k = L.scale * 13.7
        func h(_ m: Float, _ a: Float) -> Float { hash21(id * m + SIMD2(repeating: a) + SIMD2(repeating: k)) }
        let r1 = h(1.13, 7.1), r2 = h(0.83, 19.7), r3 = h(1, 43.3), r4 = h(1, 71.9)
        let root = id * cell + (SIMD2(r1, r2) - SIMD2(repeating: 0.5)) * cell * 0.8
        let g = groundForRocks(root)
        let steep = smoothf(0.3, 0.7, Float(g.slope))
        let high = smoothf(900, 1600, g.h)
        let clump = 0.35 + 1.3 * vnoise2(root * 0.021 + SIMD2(repeating: k))
        let p = L.density * min(max((0.035 + 0.75 * max(steep, high)) * clump, 0), 0.85)
        guard g.padW < 0.5, g.h > 1.5, r3 < p else { return nil }
        let size = L.scale * (0.3 + 1.3 * r4 * r4) * (1 + 0.6 * steep * r1)
        let flat = 0.55 + 0.3 * r2
        let sink = size * (0.22 + 0.5 * min(Float(g.slope), 1))
        return SIMD4(Double(root.x), Double(root.y), Double(size * 0.9), Double(size * flat * 1.06 - sink))
    }

    /// The rocks (world x, z, radius, crest height) in the 3 × 3 cells of each layer round a world point.
    static func earthRocks(near p: DVec3) -> [SIMD4<Double>] {
        if rockCache.count > 6000 { rockCache.removeAll() }
        var out: [SIMD4<Double>] = []
        for layer in 0..<rockLayers.count {
            let cell = rockLayers[layer].cell
            let ci = Int32((Float(p.x) / cell + 0.5).rounded(.down)), cj = Int32((Float(p.z) / cell + 0.5).rounded(.down))
            for dj in Int32(-1)...1 {
                for di in Int32(-1)...1 {
                    let key = SIMD3<Int32>(ci + di, cj + dj, Int32(layer))
                    if let cached = rockCache[key] {
                        if let r = cached { out.append(r) }
                        continue
                    }
                    let r = earthRock(cellId: SIMD2(Float(key.x), Float(key.y)), layer: layer)
                    rockCache[key] = .some(r)
                    if let r = r { out.append(r) }
                }
            }
        }
        return out
    }

    /// Height of the rock surface above the ground at horizontal distance² d2 from its centre (a dome), 0 off it.
    static func rockProfile(_ r: SIMD4<Double>, d2: Double) -> Double {
        guard r.w > 0, d2 < r.z * r.z else { return 0 }
        return r.w * (1 - d2 / (r.z * r.z)).squareRoot()
    }

    /// The trunks (world x, z, radius, height) of the trees in the 3 × 3 tree cells (16 m) round a world point.
    static func treeTrunks(near p: DVec3) -> [SIMD4<Double>] {
        let cell: Float = 16
        if treeCacheDensity != treeDensity || treeCache.count > 4096 { treeCache.removeAll(); treeCacheDensity = treeDensity }
        let ci = Int32((Float(p.x) / cell + 0.5).rounded(.down)), cj = Int32((Float(p.z) / cell + 0.5).rounded(.down))
        var out: [SIMD4<Double>] = []
        for dj in Int32(-1)...1 {
            for di in Int32(-1)...1 {
                let key = SIMD2<Int32>(ci + di, cj + dj)
                if let cached = treeCache[key] {
                    if let t = cached { out.append(t) }
                    continue
                }
                let id = SIMD2<Float>(Float(key.x), Float(key.y))
                let r1 = hash21(id * 1.31 + SIMD2(repeating: 3.7)), r2 = hash21(id * 0.71 + SIMD2(repeating: 11.3))
                let r3 = hash21(id + SIMD2(repeating: 29.1)), r4 = hash21(id + SIMD2(repeating: 57.9))
                let clump = vnoise2(id * cell * 0.011) * 0.7 + vnoise2(id * cell * 0.043 + SIMD2(repeating: 7)) * 0.3
                let prob = treeDensity * smoothf(0.38, 0.72, clump)
                let root = id * cell + (SIMD2(r1, r2) - SIMD2(repeating: 0.5)) * cell * 0.8
                var trunk: SIMD4<Double>? = nil
                if r3 < prob && !treeExcluded(root) && treeGroundOK(root) {
                    let oak = smoothf(0.6, 0.75, clump) * (r4 >= 0.45 ? 1 : 0)
                    let scale = (0.85 + 0.75 * r4) * (1 + 0.15 * oak)          // = treeInstance (Trees.metal)
                    let sxz = (0.92 + 0.26 * oak) * (0.9 + 0.2 * r2)
                    // the scanned trunk is ~0.1 m in radius at the base; crown from ~1.6 m
                    trunk = SIMD4(Double(root.x), Double(root.y), Double(0.1 * scale * sxz), Double(4.4 * scale))
                }
                treeCache[key] = .some(trunk)
                if let t = trunk { out.append(t) }
            }
        }
        return out
    }
}
