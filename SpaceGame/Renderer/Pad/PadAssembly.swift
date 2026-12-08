// PadAssembly.swift — the TSR launch complex (Starbase Pad B style) as a list of named pieces, each declaring what it
// stands on / hangs from, plus instanced member groups (tower lattice, stair treads, deflector ribs, deck bolts, fence
// posts) with two LODs. The renderer merges static pieces by material into GPU meshes, draws the instanced groups
// through the instanced PBR path, and draws the moving parts (chopsticks, QD arms, BQD hood) with per-frame poses.
// `PadAssembly.connectivityReport()` checks that every piece touches its declared support within 2 cm (Ren
// 2026-12-08: "nothing floating"); tools/pad_check runs it headless.
// Depends on: MeshBuilder / MeshData / Material (Renderer/Mesh*.swift, simd only), LaunchMount + PlanetSurface (Physics).
// Pad frame: origin = pad centre at grade (apron top, y = 0), x east, y up, z south (LaunchMount.swift).

import simd
import Foundation

/// Every pad material in one place (Material + its MaterialKind; PBR.metal shades kinds 15–18).
enum PadMaterial: Int, CaseIterable {
    case apron, plinth, trenchWall, trenchFloor, deckSteel, galvanized, darkSteel, paintedArm, clampWhite, houseWhite
    case ribSteel, manifold, frost, pipe, hose, grating, lamp, letters, tank, rail, rubber, glass, boltSteel

    var material: Material {
        switch self {
        case .apron: return Material(baseColor: Vec3(0.55, 0.53, 0.50), metallic: 0, roughness: 0.82, kind: .padConcrete)
        case .plinth: return Material(baseColor: Vec3(0.66, 0.60, 0.50), metallic: 0, roughness: 0.80, kind: .padConcrete)       // Pad B tan
        case .trenchWall: return Material(baseColor: Vec3(0.58, 0.56, 0.52), metallic: 0, roughness: 0.84, kind: .padConcrete)
        case .trenchFloor: return Material(baseColor: Vec3(0.40, 0.38, 0.36), metallic: 0, roughness: 0.88, kind: .padConcrete)
        case .deckSteel: return Material(baseColor: Vec3(0.50, 0.47, 0.42), metallic: 0.85, roughness: 0.55, kind: .galvanized)
        case .galvanized: return Material(baseColor: Vec3(0.56, 0.57, 0.58), metallic: 1.0, roughness: 0.48, kind: .galvanized)
        case .darkSteel: return Material(baseColor: Vec3(0.16, 0.165, 0.17), metallic: 0.6, roughness: 0.5, kind: .paint)
        case .paintedArm: return Material(baseColor: Vec3(0.09, 0.095, 0.10), metallic: 0.3, roughness: 0.55, kind: .paint)
        case .clampWhite: return Material(baseColor: Vec3(0.86, 0.86, 0.84), metallic: 0, roughness: 0.5, kind: .paint)
        case .houseWhite: return Material(baseColor: Vec3(0.88, 0.88, 0.86), metallic: 0.1, roughness: 0.45, kind: .paint)
        case .ribSteel: return Material(baseColor: Vec3(0.42, 0.40, 0.37), metallic: 1.0, roughness: 0.42, kind: .deflectorSteel)
        case .manifold: return Material(baseColor: Vec3(0.48, 0.47, 0.45), metallic: 1.0, roughness: 0.38, kind: .deflectorSteel)
        case .frost: return Material(baseColor: Vec3(0.84, 0.85, 0.86), metallic: 0.6, roughness: 0.4, kind: .frostedSteel)
        case .pipe: return Material(baseColor: Vec3(0.62, 0.62, 0.60), metallic: 0.9, roughness: 0.35, kind: .brushed)
        case .hose: return .blackPlastic
        case .grating: return Material(baseColor: Vec3(0.40, 0.41, 0.42), metallic: 1.0, roughness: 0.5, kind: .galvanized)
        case .lamp: return Material(baseColor: Vec3(0.9, 0.9, 0.9), metallic: 0, roughness: 0.4, kind: .emissive, emissive: Vec3(2.2, 2.1, 1.9))
        case .letters: return Material(baseColor: Vec3(0.03, 0.03, 0.035), metallic: 0, roughness: 0.6, kind: .paint)
        case .tank: return Material(baseColor: Vec3(0.84, 0.84, 0.82), metallic: 0.2, roughness: 0.4, kind: .paint)
        case .rail: return Material(baseColor: Vec3(0.78, 0.66, 0.10), metallic: 0.2, roughness: 0.5, kind: .paint)        // safety yellow
        case .rubber: return Material(baseColor: Vec3(0.05, 0.05, 0.05), metallic: 0, roughness: 0.8)
        case .glass: return Material(baseColor: Vec3(0.05, 0.07, 0.09), metallic: 0.9, roughness: 0.08)
        case .boltSteel: return .boltSteel
        }
    }
}

/// Parts of the pad that move during the count (engaged pose = angle / offset 0, the pose the meshes are built in).
enum PadMover: Int, CaseIterable {
    case none = 0, chopstickWest, chopstickEast, shipQD, boosterQD, bqdHood
}

/// What a piece must touch. `.ground`: the terrain / apron under it (PadAssembly.supportY); `.piece`: another named
/// piece's bounds; `.vehicle`: the TSR hull (cylinder r = StackAssembly.radius above the clamp seat).
enum PadSupport: Equatable {
    case ground
    case piece(String)
    case vehicle
}

struct PadPiece {
    var name: String
    var support: [PadSupport]           // must touch ANY of these (within PadAssembly.tolerance)
    var mat: PadMaterial
    var data: MeshData
    var mover: PadMover = .none
    var castsShadow = true
    /// Extra points that must sit on a support (e.g. both ends of a pipe on its manifolds), pad frame.
    var anchors: [Vec3] = []
    /// Anchors may also land on any member of these instanced groups (beams meet at their nodes).
    var anchorGroups: [String] = []
}

/// One instanced member: a unit mesh scaled / placed by `xform`; `a`→`b` is its centreline (for the node checks).
struct PadInstance {
    var xform: float4x4
    var a: Vec3
    var b: Vec3
    var width: Float
}

struct PadInstanceGroup {
    var name: String
    var mat: PadMaterial
    var lod0: MeshData
    var lod1: MeshData
    var instances: [PadInstance] = []
    /// Each member end (a, b) must lie on a member of these groups (incl. this one) or on one of the support pieces.
    var supportGroups: [String] = []
    var supportPieces: [String] = []
    /// Ends may stand on (or be sunk into) the ground under them (fence posts).
    var groundEnds = false
    /// Both ends must meet a node (lattice members); false: only the first end (`a`, the foot) must stand on something
    /// (bolt plates, bolts, posts).
    var bothEnds = true
    var lodNear: Float = 260          // LOD0 inside this camera distance (m)
    var lodFar: Float = 1_400         // beyond this the group is not drawn (impostor / too small to matter)
    var castsShadow = true
}

struct PadAssembly {
    var pieces: [PadPiece] = []
    var groups: [PadInstanceGroup] = []
    /// Pivot / axis of every mover (pad frame), set by the builders.
    var pivots: [PadMover: (point: Vec3, axis: Vec3)] = [:]

    static let tolerance: Float = 0.02

    // MARK: building helpers

    mutating func add(_ name: String, on support: [PadSupport], _ mat: PadMaterial, _ data: MeshData, mover: PadMover = .none,
                      shadow: Bool = true, anchors: [Vec3] = [], anchorGroups: [String] = []) {
        pieces.append(PadPiece(name: name, support: support, mat: mat, data: data, mover: mover, castsShadow: shadow,
                               anchors: anchors, anchorGroups: anchorGroups))
    }

    /// Axis-aligned box from min / max corners (pad frame).
    static func box(_ lo: Vec3, _ hi: Vec3) -> MeshData {
        var m = MeshData()
        let c: Vec3 = (lo + hi) * 0.5
        m.append(MeshBuilder.box(size: hi - lo), transform: float4x4(translation: c))
        return m
    }

    /// Box of `size` at `c`, turned by `yaw` about +Y.
    static func box(at c: Vec3, size: Vec3, yaw: Float = 0) -> MeshData {
        var m = MeshData()
        let t: float4x4 = float4x4(translation: c) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: yaw)
        m.append(MeshBuilder.box(size: size), transform: t)
        return m
    }

    /// Vertical cylinder standing on `base` (pad frame).
    static func cylinder(base: Vec3, radius: Float, height: Float, segments: Int = 24) -> MeshData {
        var m = MeshData()
        m.append(MeshBuilder.cylinder(radius: radius, height: height, segments: segments), transform: float4x4(translation: base + Vec3(0, height / 2, 0)))
        return m
    }

    /// Cylinder along a segment a→b.
    static func rod(_ a: Vec3, _ b: Vec3, radius: Float, segments: Int = 16) -> MeshData {
        let d: Vec3 = b - a
        let len: Float = simd_length(d)
        var m = MeshData()
        guard len > 1e-4 else { return m }
        let rot: float4x4 = alignY(d / len)
        let t: float4x4 = float4x4(translation: (a + b) * 0.5) * rot
        m.append(MeshBuilder.cylinder(radius: radius, height: len, segments: segments), transform: t)
        return m
    }

    /// Rotation taking +Y onto `dir` (unit).
    static func alignY(_ dir: Vec3) -> float4x4 {
        let up = Vec3(0, 1, 0)
        let axis: Vec3 = simd_cross(up, dir)
        let s: Float = simd_length(axis)
        if s > 1e-5 { return float4x4(rotationAxis: axis / s, angle: atan2f(s, simd_dot(up, dir))) }
        return simd_dot(up, dir) < 0 ? float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi) : matrix_identity_float4x4
    }

    /// Member instance from a to b of square-ish cross-section `width` (unit meshes span y 0…1, cross-section 1 × 1),
    /// rolled so its web lies in the plane of a and `webToward` (keeps lattice flanges facing out of the face).
    static func member(_ a: Vec3, _ b: Vec3, width: Float, depth: Float? = nil, webToward: Vec3? = nil) -> PadInstance {
        let d: Vec3 = b - a
        let len: Float = max(simd_length(d), 1e-4)
        let dir: Vec3 = d / len
        var rot: float4x4 = alignY(dir)
        if let w = webToward {
            // roll about the member axis so the unit mesh's local +X points along w (projected off the axis)
            let wp: Vec3 = w - dir * simd_dot(w, dir)
            let wl: Float = simd_length(wp)
            if wl > 1e-4 {
                let xNow4: Vec4 = rot * Vec4(1, 0, 0, 0)
                let xNow = Vec3(xNow4.x, xNow4.y, xNow4.z)
                let want: Vec3 = wp / wl
                let ang: Float = atan2f(simd_dot(simd_cross(xNow, want), dir), simd_dot(xNow, want))
                rot = float4x4(rotationAxis: dir, angle: ang) * rot
            }
        }
        let s: float4x4 = float4x4(scaling: Vec3(width, len, depth ?? width))
        let x: float4x4 = float4x4(translation: a) * rot * s
        return PadInstance(xform: x, a: a, b: b, width: width)
    }

    // MARK: unit meshes (y 0…1, cross-section within ±0.5)

    /// Rolled I / H section: two flanges + web (LOD0, 36 triangles with end caps).
    static func unitIBeam() -> MeshData {
        var m = MeshData()
        let tf: Float = 0.16, tw: Float = 0.12
        m.append(box(Vec3(-0.5, 0, -0.5), Vec3(0.5, 1, -0.5 + tf)))
        m.append(box(Vec3(-0.5, 0, 0.5 - tf), Vec3(0.5, 1, 0.5)))
        m.append(box(Vec3(-tw / 2, 0, -0.5 + tf), Vec3(tw / 2, 1, 0.5 - tf)))
        return m
    }
    /// Square hollow section seen from outside (LOD1 of everything, LOD0 of the columns).
    static func unitBox() -> MeshData { box(Vec3(-0.5, 0, -0.5), Vec3(0.5, 1, 0.5)) }
    static func unitTube(segments: Int) -> MeshData {
        var m = MeshData()
        m.append(MeshBuilder.cylinder(radius: 0.5, height: 1, segments: segments, capped: false), transform: float4x4(translation: Vec3(0, 0.5, 0)))
        return m
    }

    // MARK: support surfaces

    /// Terrain height in the pad frame at (x, z): the one PlanetSurface height function, mapped to the local tangent
    /// plane (the pad plane is y = −0.05 here).
    static func terrainY(_ x: Float, _ z: Float) -> Float {
        let R = PlanetSurface.radius
        let n: DVec3 = simd_normalize(DVec3(Double(x), R, Double(z)))
        let r: Double = R + PlanetSurface.height(n)
        return Float(r * n.y - R)
    }

    /// Top of whatever a grounded piece stands on at (x, z): the apron slab where there is one, else the terrain.
    static func supportY(_ x: Float, _ z: Float) -> Float {
        if LaunchPadLayout.onApron(x, z) { return 0 }
        if LaunchPadLayout.onTankFarmSlab(x, z) { return LaunchPadLayout.tankSlabTop }
        return terrainY(x, z)
    }
}

// MARK: - connectivity check

extension PadAssembly {

    struct Bounds { var lo: Vec3; var hi: Vec3 }

    static func bounds(_ m: MeshData) -> Bounds {
        let (lo, hi) = m.bounds
        return Bounds(lo: lo, hi: hi)
    }

    /// Gap between two AABBs (0 when they touch or overlap).
    static func gap(_ a: Bounds, _ b: Bounds) -> Float {
        let d: Vec3 = simd_max(simd_max(a.lo - b.hi, b.lo - a.hi), Vec3(repeating: 0))
        return simd_length(d)
    }

    static func distance(_ p: Vec3, _ b: Bounds) -> Float {
        let d: Vec3 = simd_max(simd_max(b.lo - p, p - b.hi), Vec3(repeating: 0))
        return simd_length(d)
    }

    static func segmentDistance(_ p: Vec3, _ a: Vec3, _ b: Vec3) -> Float {
        let ab: Vec3 = b - a
        let l2: Float = simd_length_squared(ab)
        let t: Float = l2 > 1e-8 ? min(max(simd_dot(p - a, ab) / l2, 0), 1) : 0
        return simd_length(p - (a + ab * t))
    }

    /// Distance from p to the TSR hull standing on the clamps (cylinder about +Y, r = StackAssembly.radius).
    static func vehicleDistance(_ p: Vec3) -> Float {
        let r: Float = Float(StackAssembly.radius)
        let y0: Float = Float(LaunchMount.seatHeight)
        let y1: Float = y0 + Float(StackAssembly.stackHeight)
        let rr: Float = simd_length(SIMD2<Float>(p.x, p.z))
        let dy: Float = max(max(y0 - p.y, p.y - y1), 0)
        return simd_length(SIMD2<Float>(abs(rr - r), dy))
    }

    /// Every piece / member that does not touch its support within `tolerance`, as readable lines. Empty = all good.
    func connectivityReport() -> (problems: [String], checked: Int) {
        var out: [String] = []
        var n = 0
        let tol = PadAssembly.tolerance
        var pieceBounds: [String: Bounds] = [:]
        for p in pieces { pieceBounds[p.name] = PadAssembly.bounds(p.data) }
        var groupByName: [String: PadInstanceGroup] = [:]
        for g in groups { groupByName[g.name] = g }

        func onGroups(_ q: Vec3, _ names: [String], skip: Int? = nil, own: String? = nil) -> Bool {
            for gname in names {
                guard let g = groupByName[gname] else { continue }
                for (k, inst) in g.instances.enumerated() {
                    if own == gname, k == skip { continue }
                    if PadAssembly.segmentDistance(q, inst.a, inst.b) <= inst.width * 0.5 + tol { return true }
                }
            }
            return false
        }
        func touches(_ b: Bounds, _ s: PadSupport, _ pts: [Vec3]) -> (Bool, Float) {
            switch s {
            case .ground:
                // the piece must reach down to the surface under its footprint centre (embedding is fine)
                let cx: Float = (b.lo.x + b.hi.x) * 0.5, cz: Float = (b.lo.z + b.hi.z) * 0.5
                let gy: Float = PadAssembly.supportY(cx, cz)
                let gapY: Float = b.lo.y - gy
                return (gapY <= tol && b.hi.y >= gy - tol, gapY)
            case .piece(let name):
                guard let pb = pieceBounds[name] else { return (false, .infinity) }
                let g = PadAssembly.gap(b, pb)
                return (g <= tol, g)
            case .vehicle:
                var best: Float = .infinity
                for q in pts { best = min(best, PadAssembly.vehicleDistance(q)) }
                return (best <= tol, best)
            }
        }

        for p in pieces {
            n += 1
            let b = pieceBounds[p.name]!
            // vehicle contact is judged at the piece's anchors (its contact face), everything else by bounds
            var ok = p.support.isEmpty                      // anchor-only pieces are judged by their anchors below
            var worst: Float = .infinity
            for s in p.support {
                let (t, g) = touches(b, s, p.anchors)
                worst = min(worst, g)
                if t { ok = true; break }
            }
            if !ok { out.append(String(format: "%@: %.3f m from its support %@", p.name, worst, "\(p.support)")) }
            // anchors that are not vehicle contacts must each land on a support piece or a member
            if !p.anchors.isEmpty && !p.support.contains(.vehicle) {
                for q in p.anchors {
                    var hit = onGroups(q, p.anchorGroups)
                    if !hit {
                        for s in p.support {
                            if case .piece(let name) = s, let pb = pieceBounds[name], PadAssembly.distance(q, pb) <= tol { hit = true; break }
                            if case .ground = s, abs(q.y - PadAssembly.supportY(q.x, q.z)) <= tol { hit = true; break }
                        }
                    }
                    if !hit { out.append(String(format: "%@: anchor (%.2f, %.2f, %.2f) is not on its support", p.name, q.x, q.y, q.z)) }
                }
            }
        }
        for g in groups {
            for (k, inst) in g.instances.enumerated() {
                n += 1
                for q in (g.bothEnds ? [inst.a, inst.b] : [inst.a]) {
                    var hit = onGroups(q, g.supportGroups, skip: k, own: g.name)
                    if !hit && g.groundEnds && q.y <= PadAssembly.supportY(q.x, q.z) + tol { hit = true }
                    if !hit {
                        for name in g.supportPieces {
                            if let pb = pieceBounds[name], PadAssembly.distance(q, pb) <= tol { hit = true; break }
                        }
                    }
                    if !hit {
                        out.append(String(format: "%@[%d]: end (%.2f, %.2f, %.2f) meets no node / support", g.name, k, q.x, q.y, q.z))
                        break
                    }
                }
            }
        }
        // the TSR on the clamps: every clamp jaw top at the seat height, under the skirt radius
        let seat = Float(LaunchMount.seatHeight)
        for p in pieces where p.name.hasPrefix("clamp.jaw") {
            n += 1
            let b = pieceBounds[p.name]!
            let rIn: Float = simd_length(SIMD2<Float>((b.lo.x + b.hi.x) * 0.5, (b.lo.z + b.hi.z) * 0.5))
            if abs(b.hi.y - seat) > tol { out.append(String(format: "%@: jaw top %.3f m vs seat %.3f m", p.name, b.hi.y, seat)) }
            if abs(rIn - Float(StackAssembly.radius)) > 0.25 { out.append(String(format: "%@: jaw at r %.2f, skirt at r %.2f", p.name, rIn, Float(StackAssembly.radius))) }
        }
        return (out, n)
    }
}
