import Foundation
import Metal
import simd

// Whole-world terrain mesh (TSR mode only): cube-sphere quadtree of 33×33-vertex patches over PlanetSurface.height.
//
// - 6 cube faces, tangent-warped (u' = tan(u·π/4)) so patches stay near-square on the sphere.
// - Each patch keeps a DOUBLE centre (Earth-centred, pad frame) and FLOAT vertex positions relative to it, so a
//   1 m patch 6,371 km from the Earth centre keeps sub-mm precision. The renderer draws each patch with a
//   camera-relative offset (patchCentreWorld − cameraWorld in double, then cast to float): floating origin.
// - Heights come straight from PlanetSurface.height, the same query the sim uses for contact. Over the ocean the mesh IS
//   the seafloor (solid, collidable ground, never a void); the water surface is a separate system (piece D/E).
//   pos.w carries the terrain height (m) so the shader can depth-colour the seafloor.
// - Skirts (hang down from the 4 edges) hide T-junction cracks between neighbours of different levels.
// - Split on screen-space error (vertex spacing projected to pixels) from the camera's double position, under a patch
//   budget per quality tier (Low 260, Medium 560, High 950). A node only splits once all its visible children are built,
//   so there are never holes or overlapping parent/child patches; merging is implicit (selection is redone each frame).
// - Patches build on a background queue (CPU heights + normals + MTLBuffer); the render thread admits at most a few
//   finished patches per frame into an LRU cache.

struct TerrainVertex {
    var pos: SIMD4<Float>     // xyz relative to the patch centre (pad-frame axes), w terrain height above datum (m; < 0 seafloor)
    var nrm: SIMD4<Float>     // xyz unit normal, w = dot(normal, radial up) (1 flat, 0 vertical)
}

/// Per-draw constants for Terrain.metal (mirrored there as TerrainDraw).
struct TerrainDraw {
    var offset: SIMD4<Float>  // xyz patch centre − camera (camera-relative, computed in double), w vertex spacing / tau
                              // (m per px: Terrain.metal geomorphs from it)
    var edges: SIMD4<Float>   // stitch step per edge (j=0, j=G−1, i=0, i=G−1): 1 = same level, 2^d = neighbour d levels coarser
}

/// Per-frame constants for Terrain.metal (mirrored there as TerrainParams).
struct TerrainParams {
    var cut0Min: SIMD4<Float> // camera-relative AABBs where the terrain is cut away (TSR flame pit, TV-1 trench)
    var cut0Max: SIMD4<Float>
    var cut1Min: SIMD4<Float>
    var cut1Max: SIMD4<Float>
    var earth: SIMD4<Float>   // xyz Earth centre camera-relative, w radius
    var detail: SIMD4<Float>  // xyz camera world position mod 4096 m (detail-noise origin), w detail octaves (tier: 3/4/5)
}

final class PlanetTerrain {
    static let gridN = 33                            // vertices per patch side
    static let maxLevel = 18                         // ≈ 1.2 m vertex spacing at the deepest level
    static let skirtVerts = 4 * gridN
    static let vertexCount = gridN * gridN + skirtVerts

    struct Node: Hashable {
        let face: Int, level: Int, x: Int, y: Int
        var key: UInt64 { UInt64(face) << 61 | UInt64(level) << 56 | UInt64(x) << 28 | UInt64(y) }
        var children: [Node] {
            [0, 1, 2, 3].map { Node(face: face, level: level + 1, x: x * 2 + ($0 & 1), y: y * 2 + ($0 >> 1)) }
        }
    }

    struct DrawItem {
        let buffer: MTLBuffer
        var draw: TerrainDraw
        let wet: Bool               // some vertex below the ocean threshold (PlanetSurface.oceanEps): the ocean pass draws it too
        let centre: SIMD3<Float>    // patch centre, Earth-centred (float: only used for radial directions)
    }

    private final class Patch {
        let buffer: MTLBuffer
        let centre: DVec3           // Earth-centred
        let bound: Double           // bounding-sphere radius about centre (incl. skirts)
        let wet: Bool
        var lastUsed: Int
        var since = -100_000        // frame it began to be drawn in place of its parent (geomorph fade-in)
        init(buffer: MTLBuffer, centre: DVec3, bound: Double, wet: Bool, lastUsed: Int) {
            self.buffer = buffer; self.centre = centre; self.bound = bound; self.wet = wet; self.lastUsed = lastUsed
        }
    }

    private struct Built {
        let node: Node
        let verts: [TerrainVertex]
        let centre: DVec3
        let bound: Double
        let wet: Bool
    }

    let device: MTLDevice
    let indexBuffer: MTLBuffer
    let indexCount: Int
    /// Indices of the 33×33 grid only (they come first in indexBuffer): the ocean pass draws no skirts, so no water
    /// curtains hang under the sea surface along tile borders.
    static let gridIndexCount = (gridN - 1) * (gridN - 1) * 6
    private var cache: [UInt64: Patch] = [:]
    private var pending = Set<UInt64>()
    private var finished: [Built] = []
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "terrain.build", qos: .userInitiated, attributes: .concurrent)
    private var frame = 0
    private var drawnLast = Set<UInt64>()          // leaves drawn the frame before (to tell a split from a merge)
    private static let maxInFlight = 6

    init?(device: MTLDevice) {
        self.device = device
        let idx = PlanetTerrain.makeIndices()
        guard let ib = device.makeBuffer(bytes: idx, length: idx.count * MemoryLayout<UInt16>.stride, options: .storageModeShared) else { return nil }
        indexBuffer = ib
        indexCount = idx.count
    }

    /// Per-tier settings: patch budget, split threshold (px of vertex spacing), patches admitted per frame.
    static func tier(_ quality: Int) -> (budget: Int, tau: Double, uploads: Int) {
        switch quality {
        case ..<1: return (340, 6, 4)
        case 1: return (720, 4, 6)
        default: return (1150, 2.8, 10)
        }
    }

    // MARK: - Per-frame selection

    /// Picks the patches to draw this frame. `viewProj` is the camera-relative view-projection, `projYScale` = proj[1][1].
    func update(camera: DVec3, earthCentre: DVec3, viewProj: float4x4, projYScale: Float, screenHeight: Float, quality: Int) -> [DrawItem] {
        frame += 1
        let t = PlanetTerrain.tier(quality)
        admitFinished(max: t.uploads)

        let camE = camera - earthCentre                    // camera, Earth-centred
        let camR = simd_length(camE)
        let R = PlanetSurface.radius
        let K = Double(screenHeight) * Double(projYScale) * 0.5      // px per (m / m)
        let planes = PlanetTerrain.frustumPlanes(viewProj)

        struct Cand { let node: Node; let sse: Double }
        var heap = Heap<Cand> { $0.sse > $1.sse }
        var leaves: [Node] = []
        var requests: [(Node, Double)] = []
        var count = 0

        // Near the camera the patches are refined all round, whatever the view direction: turning the camera then
        // never finds a missing child (which would collapse its parent to the coarse patch until the child is built —
        // the ground "glitching" while the view spins). Only far patches are culled to the view; out-of-view near
        // patches are kept (and built) but not drawn.
        let nearAll = max(3_000, (camR - R) * 3)
        func inFrustum(_ g: Geo, slack: Double = 0) -> Bool {
            let cf = (g.centre - camE).float
            for p in planes where simd_dot(SIMD3<Float>(p.x, p.y, p.z), cf) + p.w < -Float(g.bound + slack) { return false }
            return true
        }
        func visible(_ n: Node) -> (Bool, Double) {
            let g = geometry(n)
            // horizon: a sphere of radius `bound` around c is hidden when all of it is below the camera's horizon plane
            let c = g.centre
            if camR > R, simd_dot(c, camE) / camR < (R * R) / camR - g.bound * 1.05 - 2_000 { return (false, 0) }
            let rel = (c - camE)
            let dist = max(simd_length(rel) - g.bound, 1.0)
            let sse = g.spacing * K / dist
            // far ground just outside the view (up to ~30° past its edges) is still refined, one level coarser than
            // in view: turning then brings it in nearly finished instead of as big coarse tiles that rebuild level by
            // level while the view swings (the land and mountains glitching as the camera turns, anywhere on Earth)
            if dist > nearAll && !inFrustum(g) {
                return inFrustum(g, slack: dist * 0.5) ? (true, sse * 0.5) : (false, 0)
            }
            return (true, sse)
        }

        for f in 0..<6 {
            let n = Node(face: f, level: 0, x: 0, y: 0)
            let (vis, sse) = visible(n)
            guard vis else { continue }
            heap.push(Cand(node: n, sse: sse)); count += 1
        }
        while let c = heap.pop() {
            let n = c.node
            cache[n.key]?.lastUsed = frame
            if c.sse > t.tau && n.level < PlanetTerrain.maxLevel {
                var kids: [(Node, Double)] = []
                for k in n.children { let (v, s) = visible(k); if v { kids.append((k, s)) } }
                if count - 1 + kids.count <= t.budget {
                    let missing = kids.filter { cache[$0.0.key] == nil }
                    if missing.isEmpty {
                        count += kids.count - 1
                        for (k, s) in kids { heap.push(Cand(node: k, sse: s)) }
                        continue
                    }
                    for (k, s) in missing { requests.append((k, s)) }
                }
            }
            leaves.append(n)
        }

        var items: [DrawItem] = []
        items.reserveCapacity(leaves.count)
        var leafLevel: [UInt64: Int] = [:]
        leafLevel.reserveCapacity(leaves.count)
        for n in leaves where cache[n.key] != nil { leafLevel[n.key] = n.level }
        var drawnNow = Set<UInt64>()
        drawnNow.reserveCapacity(leaves.count)
        for n in leaves {
            guard let p = cache[n.key] else { requests.append((n, 1e9)); continue }   // a root still building
            // a patch that has just taken over from its parent (a split) eases in from the parent's surface over
            // ~0.4 s, even when it arrives late from the build queue; one that comes back when its children merge
            // away is already the surface they were showing
            if !drawnLast.contains(n.key) {
                let parent = n.level > 0 ? Node(face: n.face, level: n.level - 1, x: n.x / 2, y: n.y / 2).key : 0
                p.since = n.level > 0 && drawnLast.contains(parent) ? frame : -100_000
            }
            drawnNow.insert(n.key)
            if !inFrustum(geometry(n)) { continue }              // kept for turning, not drawn
            let off = (earthCentre + p.centre - camera).float
            let edges = PlanetTerrain.edgeSteps(n, leafLevel)
            let ease = min(1, Double(frame - p.since) / 24)
            let morph = geometry(n).spacing / t.tau * ease * ease * (3 - 2 * ease)
            items.append(DrawItem(buffer: p.buffer, draw: TerrainDraw(offset: SIMD4<Float>(off, Float(morph)), edges: edges),
                                  wet: p.wet, centre: p.centre.float))
        }
        drawnLast = drawnNow
        dispatch(requests)
        evict(capacity: t.budget * 3 + 64)
        return items
    }

    // MARK: - Edge stitching

    /// Stitch step for each edge of leaf n (order j=0, j=G−1, i=0, i=G−1, i.e. neighbours y−1, y+1, x−1, x+1): 2^d when
    /// the drawn neighbour across it is d levels coarser (capped at 32 = one patch edge), else 1. Neighbours across a
    /// cube-face border are not resolved (step 1: the skirts cover those 12 seams, none near the pad).
    static func edgeSteps(_ n: Node, _ leaves: [UInt64: Int]) -> SIMD4<Float> {
        let side = 1 << n.level
        let offs: [(Int, Int)] = [(0, -1), (0, 1), (-1, 0), (1, 0)]
        var out = SIMD4<Float>(1, 1, 1, 1)
        for (e, o) in offs.enumerated() {
            let nx = n.x + o.0, ny = n.y + o.1
            if nx < 0 || ny < 0 || nx >= side || ny >= side { continue }
            var lv = n.level, x = nx, y = ny
            while lv >= 0 {
                let key = Node(face: n.face, level: lv, x: x, y: y).key
                if leaves[key] != nil { break }
                lv -= 1; x >>= 1; y >>= 1
            }
            if lv < 0 { continue }                               // neighbour finer or not drawn: it stitches to us
            let d = n.level - lv
            if d > 0 { out[e] = Float(1 << min(d, 5)) }
        }
        return out
    }

    // MARK: - Node geometry (no heights: used for selection before a patch exists)

    private struct Geo { let centre: DVec3; let bound: Double; let spacing: Double }

    private func geometry(_ n: Node) -> Geo {
        let edge = PlanetSurface.radius * (Double.pi / 2) / Double(1 << n.level)
        if let p = cache[n.key] { return Geo(centre: p.centre, bound: p.bound, spacing: edge / 32) }
        let s = 1.0 / Double(1 << n.level)
        let u = -1 + (Double(n.x) + 0.5) * 2 * s, v = -1 + (Double(n.y) + 0.5) * 2 * s
        let c = PlanetTerrain.direction(face: n.face, u: u, v: v) * PlanetSurface.radius
        // unbuilt: half-diagonal of the patch + room for relief (seafloor −4 km .. ranges ~8 km)
        return Geo(centre: c, bound: edge * 0.75 + min(edge, 8_500), spacing: edge / 32)
    }

    static func faceBasis(_ f: Int) -> (DVec3, DVec3, DVec3) {     // (N, U, V) with U × V = N (outward)
        switch f {
        case 0: return (DVec3(1, 0, 0), DVec3(0, 1, 0), DVec3(0, 0, 1))
        case 1: return (DVec3(-1, 0, 0), DVec3(0, 0, 1), DVec3(0, 1, 0))
        case 2: return (DVec3(0, 1, 0), DVec3(0, 0, 1), DVec3(1, 0, 0))
        case 3: return (DVec3(0, -1, 0), DVec3(1, 0, 0), DVec3(0, 0, 1))
        case 4: return (DVec3(0, 0, 1), DVec3(1, 0, 0), DVec3(0, 1, 0))
        default: return (DVec3(0, 0, -1), DVec3(0, 1, 0), DVec3(1, 0, 0))
        }
    }

    /// Unit direction for cube-face coords u, v ∈ [−1, 1] (tangent warp).
    static func direction(face: Int, u: Double, v: Double) -> DVec3 {
        let (N, U, V) = faceBasis(face)
        return simd_normalize(N + U * tan(u * Double.pi / 4) + V * tan(v * Double.pi / 4))
    }

    // MARK: - Patch build (background)

    private static func build(_ n: Node) -> Built {
        let G = gridN, E = G + 2                       // one extra ring for seamless normals
        let R = PlanetSurface.radius
        let s = 1.0 / Double(1 << n.level)
        let u0 = -1 + Double(n.x) * 2 * s, v0 = -1 + Double(n.y) * 2 * s
        let step = 2 * s / Double(G - 1)
        var pos = [DVec3](repeating: .zero, count: E * E)
        var hts = [Float](repeating: 0, count: E * E)
        for j in 0..<E {
            for i in 0..<E {
                let d = direction(face: n.face, u: u0 + Double(i - 1) * step, v: v0 + Double(j - 1) * step)
                let h = PlanetSurface.height(SIMD3<Float>(d))            // same query as the sim (seafloor is solid)
                hts[j * E + i] = h
                pos[j * E + i] = d * (R + Double(h))
            }
        }
        let cDir = direction(face: n.face, u: u0 + s, v: v0 + s)
        let centre = cDir * (R + Double(PlanetSurface.height(SIMD3<Float>(cDir))))
        let edge = R * (Double.pi / 2) * s
        let skirt = max(edge / 32 * 1.5, 2.0) + edge * 0.002

        var verts = [TerrainVertex]()
        verts.reserveCapacity(vertexCount)
        var bound = 0.0
        func vertex(_ i: Int, _ j: Int, drop: Double) -> TerrainVertex {
            let k = (j + 1) * E + (i + 1)
            let p = pos[k]
            let up = simd_normalize(p)
            let du = pos[k + 1] - pos[k - 1], dv = pos[k + E] - pos[k - E]
            var nrm = simd_normalize(simd_cross(du, dv))
            if simd_dot(nrm, up) < 0 { nrm = -nrm }
            let q = p - up * drop - centre
            bound = max(bound, simd_length(q))
            return TerrainVertex(pos: SIMD4<Float>(q.float, hts[k]), nrm: SIMD4<Float>(nrm.float, Float(simd_dot(nrm, up))))
        }
        for j in 0..<G { for i in 0..<G { verts.append(vertex(i, j, drop: 0)) } }
        for i in 0..<G { verts.append(vertex(i, 0, drop: skirt)) }          // edge 0: j = 0
        for i in 0..<G { verts.append(vertex(i, G - 1, drop: skirt)) }      // edge 1: j = G−1
        for j in 0..<G { verts.append(vertex(0, j, drop: skirt)) }          // edge 2: i = 0
        for j in 0..<G { verts.append(vertex(G - 1, j, drop: skirt)) }      // edge 3: i = G−1
        var wet = false
        for j in 1...G where !wet { for i in 1...G where hts[j * E + i] < PlanetSurface.oceanEps { wet = true; break } }
        return Built(node: n, verts: verts, centre: centre, bound: bound, wet: wet)
    }

    static func makeIndices() -> [UInt16] {
        let G = gridN
        var idx = [UInt16]()
        idx.reserveCapacity((G - 1) * (G - 1) * 6 + 4 * (G - 1) * 6)
        func v(_ i: Int, _ j: Int) -> UInt16 { UInt16(j * G + i) }
        for j in 0..<(G - 1) {
            for i in 0..<(G - 1) {
                let a = v(i, j), b = v(i + 1, j), c = v(i, j + 1), d = v(i + 1, j + 1)
                idx += [a, b, c, b, d, c]
            }
        }
        let base = G * G
        let edges: [(Int) -> UInt16] = [{ v($0, 0) }, { v($0, G - 1) }, { v(0, $0) }, { v(G - 1, $0) }]
        for (e, top) in edges.enumerated() {
            for k in 0..<(G - 1) {
                let a = top(k), b = top(k + 1)
                let sa = UInt16(base + e * G + k), sb = UInt16(base + e * G + k + 1)
                idx += [a, b, sa, b, sb, sa]
            }
        }
        return idx
    }

    // MARK: - Queue, upload cap, LRU

    private func dispatch(_ reqs: [(Node, Double)]) {
        guard !reqs.isEmpty else { return }
        lock.lock()
        var slots = PlanetTerrain.maxInFlight - pending.count
        lock.unlock()
        guard slots > 0 else { return }
        for (n, _) in reqs.sorted(by: { $0.1 > $1.1 }) {
            guard slots > 0 else { break }
            let key = n.key
            if cache[key] != nil { continue }
            lock.lock()
            let dup = pending.contains(key)
            if !dup { pending.insert(key) }
            lock.unlock()
            if dup { continue }
            slots -= 1
            queue.async { [weak self] in
                let b = PlanetTerrain.build(n)
                guard let s = self else { return }
                s.lock.lock(); s.finished.append(b); s.lock.unlock()
            }
        }
    }

    private func admitFinished(max cap: Int) {
        lock.lock()
        let take = Array(finished.prefix(cap))
        finished.removeFirst(take.count)
        for b in take { pending.remove(b.node.key) }
        lock.unlock()
        for b in take {
            let len = b.verts.count * MemoryLayout<TerrainVertex>.stride
            guard let buf = b.verts.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: len, options: .storageModeShared) } })
            else { continue }
            cache[b.node.key] = Patch(buffer: buf, centre: b.centre, bound: b.bound, wet: b.wet, lastUsed: frame)
        }
    }

    private func evict(capacity: Int) {
        guard cache.count > capacity else { return }
        let old = cache.filter { $0.value.lastUsed < frame }.sorted { $0.value.lastUsed < $1.value.lastUsed }
        for (k, _) in old.prefix(cache.count - capacity) { cache.removeValue(forKey: k) }
    }

    // MARK: - Culling helpers

    /// Left/right/bottom/top planes of a camera-relative view-projection (normalised; inside when dot(n, p) + w ≥ 0).
    static func frustumPlanes(_ m: float4x4) -> [SIMD4<Float>] {
        let r0 = SIMD4<Float>(m.columns.0.x, m.columns.1.x, m.columns.2.x, m.columns.3.x)
        let r1 = SIMD4<Float>(m.columns.0.y, m.columns.1.y, m.columns.2.y, m.columns.3.y)
        let r3 = SIMD4<Float>(m.columns.0.w, m.columns.1.w, m.columns.2.w, m.columns.3.w)
        return [r3 + r0, r3 - r0, r3 + r1, r3 - r1].map { (p: SIMD4<Float>) -> SIMD4<Float> in
            let l = simd_length(SIMD3<Float>(p.x, p.y, p.z))
            return l > 0 ? p / l : p
        }
    }
}

/// Minimal binary heap (max by `above`).
struct Heap<T> {
    private var a: [T] = []
    let above: (T, T) -> Bool
    init(_ above: @escaping (T, T) -> Bool) { self.above = above }
    mutating func push(_ x: T) {
        a.append(x)
        var i = a.count - 1
        while i > 0 { let p = (i - 1) / 2; if above(a[i], a[p]) { a.swapAt(i, p); i = p } else { break } }
    }
    mutating func pop() -> T? {
        guard !a.isEmpty else { return nil }
        a.swapAt(0, a.count - 1)
        let top = a.removeLast()
        var i = 0
        while true {
            let l = 2 * i + 1, r = l + 1
            var m = i
            if l < a.count && above(a[l], a[m]) { m = l }
            if r < a.count && above(a[r], a[m]) { m = r }
            if m == i { break }
            a.swapAt(i, m); i = m
        }
        return top
    }
}
