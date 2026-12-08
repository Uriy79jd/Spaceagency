import Foundation
import simd

// Part system, simulation side (Foundation + simd only: no Metal / UIKit / SwiftUI — ports to Android).
//
// A `PartTemplate` is a part definition: id, kind, procedural mesh key + parameters (the renderer turns those
// into geometry, see PartMeshes.swift), attach nodes, optional thrust axis, and mass properties. A vehicle is
// a `VehicleAssembly`: part instances (template + transform in the vehicle body frame, optionally parented to
// another instance's attach node) plus procedural lines (feed lines / conduits / raceways) routed between
// attach nodes. The assembly sums mass, centre of mass and the full inertia tensor for the 6-DOF body, and
// lists every thruster (position + exhaust axis + max force) for the actuators.
//
// Conventions: body frame +Y = vehicle axis (up), metres, kg. Part local frames are documented per template.

/// A point on a part where another part or a line attaches. `direction` is the outward normal of the
/// attachment face (a child part's own "mount" node is placed against it, facing back).
struct AttachNode {
    var id: String
    var position: DVec3
    var direction: DVec3
    /// Local "up" hint used to fix the roll of a child attached here (any vector not parallel to direction).
    var up: DVec3 = DVec3(0, 1, 0)
}

/// Symmetric 3×3 inertia tensor (kg·m²). Plain Swift so the sim does not need simd matrix types.
struct InertiaTensor {
    var xx = 0.0, yy = 0.0, zz = 0.0, xy = 0.0, xz = 0.0, yz = 0.0
    static let zero = InertiaTensor()

    static func diagonal(_ d: DVec3) -> InertiaTensor { InertiaTensor(xx: d.x, yy: d.y, zz: d.z) }

    func apply(_ v: DVec3) -> DVec3 {
        DVec3(xx * v.x + xy * v.y + xz * v.z, xy * v.x + yy * v.y + yz * v.z, xz * v.x + yz * v.y + zz * v.z)
    }
    static func + (a: InertiaTensor, b: InertiaTensor) -> InertiaTensor {
        InertiaTensor(xx: a.xx + b.xx, yy: a.yy + b.yy, zz: a.zz + b.zz, xy: a.xy + b.xy, xz: a.xz + b.xz, yz: a.yz + b.yz)
    }
    /// R I Rᵀ for a rotation q (part frame → body frame).
    func rotated(_ q: simd_quatd) -> InertiaTensor {
        let c0 = simd_act(q, DVec3(1, 0, 0)), c1 = simd_act(q, DVec3(0, 1, 0)), c2 = simd_act(q, DVec3(0, 0, 1))
        // columns of R are c0, c1, c2; M = R I; result = M Rᵀ
        let ic0 = apply(DVec3(1, 0, 0)), ic1 = apply(DVec3(0, 1, 0)), ic2 = apply(DVec3(0, 0, 1))
        func rv(_ v: DVec3) -> DVec3 { c0 * v.x + c1 * v.y + c2 * v.z }
        let m0 = rv(ic0), m1 = rv(ic1), m2 = rv(ic2)        // columns of R I
        // (R I Rᵀ)_ij = Σ_k (RI)_ik R_jk
        func e(_ i: Int, _ j: Int) -> Double {
            let rj = DVec3(c0[j], c1[j], c2[j])
            return m0[i] * rj.x + m1[i] * rj.y + m2[i] * rj.z
        }
        return InertiaTensor(xx: e(0, 0), yy: e(1, 1), zz: e(2, 2), xy: e(0, 1), xz: e(0, 2), yz: e(1, 2))
    }
    /// Parallel-axis term for a point mass m at offset d from the reference point.
    static func pointMass(_ m: Double, at d: DVec3) -> InertiaTensor {
        let d2 = simd_dot(d, d)
        return InertiaTensor(xx: m * (d2 - d.x * d.x), yy: m * (d2 - d.y * d.y), zz: m * (d2 - d.z * d.z),
                             xy: -m * d.x * d.y, xz: -m * d.x * d.z, yz: -m * d.y * d.z)
    }
}

enum PartKind: String {
    case tankBarrel, dome, aftSkirt, landingLeg, rcsThruster, rcsPod, engineMount, engine, domeFitting
    case hatch, raceway, equipment, ballast, line
    case interstage, thrustStructure, fairingHalf, payloadAdapter, payload
}

/// A part definition. `mesh` + `params` drive the procedural mesh builder (renderer side); everything else is
/// what the simulation needs.
struct PartTemplate {
    var id: String
    var name: String
    var kind: PartKind
    var mesh: String
    var params: [String: Double] = [:]
    var massKg: Double
    /// Centre of mass in the part frame.
    var com: DVec3 = .zero
    /// Inertia about the part's own CoM, part frame.
    var inertia: InertiaTensor = .zero
    var nodes: [AttachNode] = []
    /// Exhaust direction in the part frame (thrust on the vehicle is opposite), when the part makes thrust.
    var thrustAxis: DVec3? = nil
    var maxThrustN: Double = 0
    /// Nozzle exit point in the part frame (where plumes / puffs start).
    var thrustOrigin: DVec3 = .zero

    func node(_ id: String) -> AttachNode? { nodes.first { $0.id == id } }
    func p(_ k: String, _ d: Double = 0) -> Double { params[k] ?? d }
}

/// Rigid transform part frame → body frame.
struct PartTransform {
    var rotation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    var translation = DVec3.zero
    static let identity = PartTransform()
    func point(_ p: DVec3) -> DVec3 { translation + simd_act(rotation, p) }
    func vector(_ v: DVec3) -> DVec3 { simd_act(rotation, v) }
    static func * (a: PartTransform, b: PartTransform) -> PartTransform {
        PartTransform(rotation: a.rotation * b.rotation, translation: a.point(b.translation))
    }
    static func rotationY(_ angle: Double, at t: DVec3 = .zero) -> PartTransform {
        PartTransform(rotation: simd_quatd(angle: angle, axis: DVec3(0, 1, 0)), translation: t)
    }
}

/// Quaternion turning unit vector a onto unit vector b (shortest arc). Foundation-only (no simd_quatd(from:to:)).
func quatFromTo(_ a: DVec3, _ b: DVec3) -> simd_quatd {
    let d = simd_dot(a, b)
    if d < -0.999999 {
        var axis = simd_cross(DVec3(1, 0, 0), a)
        if simd_length(axis) < 1e-6 { axis = simd_cross(DVec3(0, 0, 1), a) }
        return simd_quatd(angle: .pi, axis: simd_normalize(axis))
    }
    let c = simd_cross(a, b)
    return simd_normalize(simd_quatd(ix: c.x, iy: c.y, iz: c.z, r: 1 + d))
}

/// Frame whose local +Y = `axis` and local +Z points as close as possible to `toward`.
func frameAligning(axis: DVec3, toward: DVec3) -> simd_quatd {
    let y = simd_normalize(axis)
    var z = toward - y * simd_dot(toward, y)
    if simd_length(z) < 1e-6 { z = abs(y.x) < 0.9 ? DVec3(1, 0, 0) : DVec3(0, 0, 1); z -= y * simd_dot(z, y) }
    z = simd_normalize(z)
    let q1 = quatFromTo(DVec3(0, 1, 0), y)
    let z1 = simd_act(q1, DVec3(0, 0, 1))
    // twist about y to bring z1 onto z
    let ang = atan2(simd_dot(simd_cross(z1, z), y), simd_dot(z1, z))
    return simd_quatd(angle: ang, axis: y) * q1
}

struct PartInstance {
    var name: String
    var template: PartTemplate
    var transform: PartTransform          // part frame → body frame
    var parent: Int? = nil                // instance index this one is attached to (bookkeeping / editor)

    func nodeBody(_ id: String) -> (position: DVec3, direction: DVec3)? {
        guard let n = template.node(id) else { return nil }
        return (transform.point(n.position), simd_normalize(transform.vector(n.direction)))
    }
}

/// End of a procedural line: an attach node of an instance, or a free port on the hull (body frame).
enum LineEnd {
    case node(Int, String)
    case port(DVec3, DVec3)
}

/// Feed line / conduit / raceway: a procedural pipe between two ends, routed along the hull at a standoff,
/// held by clamps. The geometry (route points) is computed here so the sim knows its mass / CoM and the
/// renderer sweeps exactly the same route.
struct LineSpec {
    enum Style: String { case pipe, conduit, raceway }
    var name: String
    var from: LineEnd
    var to: LineEnd
    var radius: Double
    var style: Style = .pipe
    var standoff = 0.18                    // m off the hull surface
    var clampSpacing = 1.2                 // m between clamp brackets (0 = none)
    var linearDensity = 6.0                // kg/m (pipe + fluid)
    /// Extra waypoints given as (angle around the axis rad, height m); routed at hull radius + standoff.
    var via: [SIMD2<Double>] = []
    /// Resolved route in the body frame (filled by VehicleAssembly.resolveLines).
    var route: [DVec3] = []
}

/// Hull radius as a function of height (for routing lines and placing surface parts).
struct HullProfile {
    var points: [SIMD2<Double>]            // (y, r), increasing y
    func radius(at y: Double) -> Double {
        guard let f = points.first, let l = points.last else { return 0 }
        if y <= f.x { return f.y }
        if y >= l.x { return l.y }
        for i in 1..<points.count where y <= points[i].x {
            let a = points[i - 1], b = points[i]
            let t = (y - a.x) / max(b.x - a.x, 1e-9)
            return a.y + (b.y - a.y) * t
        }
        return l.y
    }
}

struct ThrusterRef {
    var instance: Int
    var position: DVec3                    // nozzle exit, body frame
    var exhaust: DVec3                     // unit, body frame
    var maxForce: Double
}

struct AssemblyMass {
    var mass: Double
    var com: DVec3
    var inertia: InertiaTensor             // about `com`, body frame
}

final class VehicleAssembly {
    let name: String
    private(set) var instances: [PartInstance] = []
    private(set) var lines: [LineSpec] = []
    var hull: HullProfile

    init(name: String, hull: HullProfile) {
        self.name = name
        self.hull = hull
    }

    @discardableResult
    func add(_ name: String, _ t: PartTemplate, _ xf: PartTransform) -> Int {
        instances.append(PartInstance(name: name, template: t, transform: xf))
        return instances.count - 1
    }

    /// Attach a child part so its `childNode` sits on `parent`'s `parentNode`, facing it (directions opposed),
    /// rotated `roll` about the node axis.
    @discardableResult
    func attach(_ name: String, _ t: PartTemplate, childNode: String, to parent: Int, node parentNode: String, roll: Double = 0) -> Int {
        let pi = instances[parent]
        guard let pn = pi.template.node(parentNode), let cn = t.node(childNode) else {
            return add(name, t, pi.transform)
        }
        let pPos = pi.transform.point(pn.position)
        let pDir = simd_normalize(pi.transform.vector(pn.direction))
        let pUp = pi.transform.vector(pn.up)
        // child frame: its node direction must point along −pDir, its node up along pUp (then roll)
        let qc = frameAligning(axis: cn.direction, toward: cn.up)        // child node frame in child part frame
        let qp = frameAligning(axis: -pDir, toward: pUp)                 // desired node frame in body
        let rollQ = simd_quatd(angle: roll, axis: -pDir)
        let rot = rollQ * qp * qc.inverse
        let trans = pPos - simd_act(rot, cn.position)
        instances.append(PartInstance(name: name, template: t, transform: PartTransform(rotation: rot, translation: trans), parent: parent))
        return instances.count - 1
    }

    func addLine(_ l: LineSpec) { lines.append(l) }

    func instance(named n: String) -> Int? { instances.firstIndex { $0.name == n } }

    func endPoint(_ e: LineEnd) -> (DVec3, DVec3) {
        switch e {
        case .port(let p, let d): return (p, simd_normalize(d))
        case .node(let i, let id): return instances[i].nodeBody(id) ?? (instances[i].transform.translation, DVec3(0, 1, 0))
        }
    }

    /// Route every line: leave each end along its node direction, then run along the hull at the standoff
    /// (interpolating angle and height in cylindrical coordinates through the `via` points).
    func resolveLines() {
        for li in lines.indices {
            var l = lines[li]
            let (a, da) = endPoint(l.from)
            let (b, db) = endPoint(l.to)
            let lead = max(l.standoff, 0.25)
            let a1 = a + da * lead, b1 = b + db * lead
            func cyl(_ p: DVec3) -> SIMD2<Double> { SIMD2(atan2(p.z, p.x), p.y) }
            var keys: [SIMD2<Double>] = [cyl(a1)] + l.via + [cyl(b1)]
            // unwrap angles so interpolation takes the short way
            for i in 1..<keys.count {
                var d = keys[i].x - keys[i - 1].x
                while d > .pi { d -= 2 * .pi }
                while d < -.pi { d += 2 * .pi }
                keys[i].x = keys[i - 1].x + d
            }
            var route: [DVec3] = [a, a1]
            for i in 0..<(keys.count - 1) {
                let k0 = keys[i], k1 = keys[i + 1]
                let r0 = hull.radius(at: k0.y), r1 = hull.radius(at: k1.y)
                let span = max(abs(k1.y - k0.y), abs(k1.x - k0.x) * (r0 + r1) * 0.5)
                let n = max(1, Int(span / 0.9))
                for s in 1...n {
                    let t = Double(s) / Double(n)
                    if i == keys.count - 2 && s == n { break }
                    let k = k0 + (k1 - k0) * t
                    let r = hull.radius(at: k.y) + l.standoff
                    route.append(DVec3(cos(k.x) * r, k.y, sin(k.x) * r))
                }
            }
            route += [b1, b]
            l.route = route
            lines[li] = l
        }
    }

    static func length(_ pts: [DVec3]) -> Double {
        var s = 0.0
        for i in 1..<max(pts.count, 1) { s += simd_length(pts[i] - pts[i - 1]) }
        return s
    }

    /// Dry mass properties of everything in the assembly (parts + lines), body frame.
    func massProperties() -> AssemblyMass {
        var items: [(Double, DVec3, InertiaTensor)] = []
        for inst in instances where inst.template.massKg > 0 {
            let c = inst.transform.point(inst.template.com)
            items.append((inst.template.massKg, c, inst.template.inertia.rotated(inst.transform.rotation)))
        }
        for l in lines where l.route.count > 1 {
            for i in 1..<l.route.count {
                let seg = simd_length(l.route[i] - l.route[i - 1])
                let m = seg * l.linearDensity
                if m > 0 { items.append((m, (l.route[i] + l.route[i - 1]) * 0.5, .zero)) }
            }
        }
        var m = 0.0, mc = DVec3.zero
        for (pm, c, _) in items { m += pm; mc += c * pm }
        let com = m > 0 ? mc / m : .zero
        var I = InertiaTensor.zero
        for (pm, c, Ic) in items { I = I + Ic + InertiaTensor.pointMass(pm, at: c - com) }
        return AssemblyMass(mass: m, com: com, inertia: I)
    }

    /// Every thrust-producing part of `kind`, in the body frame.
    func thrusters(kind: PartKind) -> [ThrusterRef] {
        instances.enumerated().compactMap { (i, inst) in
            guard inst.template.kind == kind, let ax = inst.template.thrustAxis else { return nil }
            return ThrusterRef(instance: i, position: inst.transform.point(inst.template.thrustOrigin),
                               exhaust: simd_normalize(inst.transform.vector(ax)), maxForce: inst.template.maxThrustN)
        }
    }
}

// MARK: - Part library (definitions). Parametric templates: mass and inertia come from the geometry.

enum PartLibrary {
    static let steelDensity = 7_900.0          // 304L stainless

    /// Cylindrical tank barrel. Part frame: origin at the bottom centre, +Y up. Thin shell of `wall` thickness,
    /// weld rings every `ring` m, `stringers` external stringers. Nodes: "bottom" (−Y), "top" (+Y).
    static func tankBarrel(radius r: Double, height h: Double, wall: Double = 0.004, ring: Double = 1.8, stringers: Int = 0) -> PartTemplate {
        let shell = 2 * Double.pi * r * h * wall * steelDensity
        let m = shell * 1.15 + Double(stringers) * h * 9   // weld lands + stringers
        let I = InertiaTensor.diagonal(DVec3(m * (r * r / 2 + h * h / 12), m * r * r, m * (r * r / 2 + h * h / 12)))
        return PartTemplate(id: "tankBarrel", name: "Stainless Tank Barrel", kind: .tankBarrel, mesh: "tankBarrel",
                            params: ["radius": r, "height": h, "ring": ring, "stringers": Double(stringers), "wrinkle": 1],
                            massKg: m, com: DVec3(0, h / 2, 0), inertia: I,
                            nodes: [AttachNode(id: "bottom", position: .zero, direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "top", position: DVec3(0, h, 0), direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))])
    }

    /// Elliptical dome. Part frame: origin at the rim centre, the dome bulges toward +Y (`height` above the rim).
    /// Mount it inverted (rotated π about X) for an aft dome. Nodes: "rim" (−Y), "apex" (+Y).
    static func dome(radius r: Double, height h: Double, wall: Double = 0.0045, id: String = "dome") -> PartTemplate {
        // half of a spheroid's surface (Knud Thomsen approximation, p = 1.6075)
        let pe = 1.6075
        let area = 2 * Double.pi * pow((pow(r, 2 * pe) + 2 * pow(r * h, pe)) / 3, 1 / pe)
        let m = area * wall * steelDensity * 1.1
        let cy = h * 0.42
        let I = InertiaTensor.diagonal(DVec3(m * (r * r / 3 + h * h / 10), m * r * r * 0.6, m * (r * r / 3 + h * h / 10)))
        return PartTemplate(id: id, name: "Stainless Dome", kind: .dome, mesh: "dome", params: ["radius": r, "height": h],
                            massKg: m, com: DVec3(0, cy, 0), inertia: I,
                            nodes: [AttachNode(id: "rim", position: .zero, direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "apex", position: DVec3(0, h, 0), direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))])
    }

    /// Conical aft skirt from `bottomRadius` (at y = 0) to `topRadius` (y = height). Nodes "bottom", "top".
    static func aftSkirt(bottomRadius rb: Double, topRadius rt: Double, height h: Double, wall: Double = 0.006) -> PartTemplate {
        let slant = sqrt(h * h + (rt - rb) * (rt - rb))
        let m = Double.pi * (rb + rt) * slant * wall * steelDensity * 1.2
        let ra = (rb + rt) / 2
        let I = InertiaTensor.diagonal(DVec3(m * (ra * ra / 2 + h * h / 12), m * ra * ra, m * (ra * ra / 2 + h * h / 12)))
        return PartTemplate(id: "aftSkirt", name: "Conical Aft Skirt", kind: .aftSkirt, mesh: "aftSkirt",
                            params: ["bottomRadius": rb, "topRadius": rt, "height": h],
                            massKg: m, com: DVec3(0, h * (rb + 2 * rt) / (3 * (rb + rt)), 0), inertia: I,
                            nodes: [AttachNode(id: "bottom", position: .zero, direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "top", position: DVec3(0, h, 0), direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))])
    }

    /// Tripod landing leg, built in a vertical plane. Part frame: origin at the upper hinge on the hull, +Z =
    /// outward (radial), +Y up. The main strut runs down/out to the foot pad (the ground contact), a brace runs
    /// from the hull lower down out to the strut, and an aero fairing sheet fills the triangle between strut and
    /// hull. Params (part frame): footOut, footDown (pad bottom below the hinge), braceDown, braceIn (hull
    /// attachment of the brace, measured from the hinge), braceAt (fraction along the strut).
    /// Nodes: "hinge" (−Z, onto the hull), "brace" (−Z, lower hull fitting), "foot" (−Y, pad bottom).
    static func landingLeg(footOut: Double, footDown: Double, braceDown: Double, braceIn: Double, braceAt: Double = 0.82,
                           strutRadius: Double = 0.26, padRadius: Double = 0.8) -> PartTemplate {
        let strutLen = sqrt(footOut * footOut + footDown * footDown)
        let mStrut = 2 * Double.pi * strutRadius * 0.012 * strutLen * steelDensity * 1.3   // 12 mm wall tube + end fittings
        let pB = DVec3(0, -footDown * braceAt, footOut * braceAt)
        let braceLen = simd_length(pB - DVec3(0, -braceDown, -braceIn))
        let mBrace = braceLen * 95
        let mPad = 420.0, mFairing = 0.5 * footOut * footDown * 0.45 * 0.003 * steelDensity, mHinge = 260.0
        let m = mStrut + mBrace + mPad + mFairing + mHinge
        // split into typed terms: the one-line sum timed out the type checker
        let cStrut: DVec3 = DVec3(0, -footDown / 2, footOut / 2) * (mStrut + mFairing)
        let braceEnd: DVec3 = pB + DVec3(0, -braceDown, -braceIn)
        let cBrace: DVec3 = braceEnd * (0.5 * mBrace)
        let cPad: DVec3 = DVec3(0, -footDown, footOut) * mPad
        let com: DVec3 = (cStrut + cBrace + cPad) / m
        // slender rod along the strut + pad, about the leg CoM (approximate)
        let ilen = (mStrut + mBrace) * strutLen * strutLen / 12
        let I = InertiaTensor.diagonal(DVec3(ilen, ilen * 0.15, ilen))
        return PartTemplate(id: "landingLeg", name: "Tripod Landing Leg", kind: .landingLeg, mesh: "landingLeg",
                            params: ["footOut": footOut, "footDown": footDown, "braceDown": braceDown, "braceIn": braceIn,
                                     "braceAt": braceAt, "strutRadius": strutRadius, "padRadius": padRadius],
                            massKg: m, com: com, inertia: I,
                            nodes: [AttachNode(id: "hinge", position: .zero, direction: DVec3(0, 0, -1)),
                                    AttachNode(id: "brace", position: DVec3(0, -braceDown, -braceIn), direction: DVec3(0, 0, -1)),
                                    AttachNode(id: "foot", position: DVec3(0, -footDown, footOut), direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1))])
    }

    /// Cold-gas RCS thruster (after Ren's Apollo quad / 4-chamber pod references): mounting flange + valve body,
    /// short chamber, throat and a radiation-cooled bell with stiffening bands. Part frame: origin = mount face
    /// on the pod housing, the nozzle points along +Y (exhaust +Y). Nodes: "mount" (−Y), "feed" (side port the
    /// propellant line attaches to), "exit". Thrust axis +Y.
    static func rcsThruster(force: Double = 6_000, exitRadius: Double = 0.17, length: Double = 0.56) -> PartTemplate {
        let m = 7.5
        return PartTemplate(id: "rcsThruster", name: "N₂ RCS Thruster", kind: .rcsThruster, mesh: "rcsThruster",
                            params: ["exitRadius": exitRadius, "length": length],
                            massKg: m, com: DVec3(0, length * 0.35, 0),
                            inertia: InertiaTensor.diagonal(DVec3(m * length * length / 12, m * exitRadius * exitRadius / 2, m * length * length / 12)),
                            nodes: [AttachNode(id: "mount", position: .zero, direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "feed", position: DVec3(0, length * 0.14, -0.07), direction: DVec3(0, 0, -1)),
                                    AttachNode(id: "exit", position: DVec3(0, length, 0), direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))],
                            thrustAxis: DVec3(0, 1, 0), maxThrustN: force, thrustOrigin: DVec3(0, length, 0))
    }

    /// RCS pod housing (Apollo-quad style box on a hull bracket, cartridge valves on top, two propellant fittings
    /// underneath). Part frame: origin = bracket face on the hull, +Z outward, +Y up, +X tangential. Nodes: "hull"
    /// (−Z), four thruster mounts "t+x", "t−x" (tangential, roll / lateral), "t+y", "t−y" (axial), "feed" (−Y
    /// fitting the N₂ line connects to).
    static func rcsPod() -> PartTemplate {
        let w = 0.62, hgt = 0.74, d = 0.42, off = 0.34
        let c = DVec3(0, 0, off)
        return PartTemplate(id: "rcsPod", name: "RCS Quad Housing", kind: .rcsPod, mesh: "rcsPod",
                            params: ["width": w, "height": hgt, "depth": d, "offset": off],
                            massKg: 48, com: c, inertia: InertiaTensor.diagonal(DVec3(4, 4, 4)),
                            nodes: [AttachNode(id: "hull", position: .zero, direction: DVec3(0, 0, -1)),
                                    AttachNode(id: "t+x", position: c + DVec3(w / 2 + 0.07, 0, 0), direction: DVec3(1, 0, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "t-x", position: c + DVec3(-w / 2 - 0.07, 0, 0), direction: DVec3(-1, 0, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "t+y", position: c + DVec3(0, hgt / 2 + 0.07, 0), direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "t-y", position: c + DVec3(0, -hgt / 2 - 0.07, 0), direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "feed", position: c + DVec3(0.12, -hgt / 2, -d * 0.2), direction: DVec3(0, -1, 0))])
    }

    /// Raptor engine mount: thrust puck + thrust-structure struts under the (inverted) aft dome. Part frame:
    /// origin at the engine attach face, +Y up into the vehicle. Nodes "engine" (−Y, the Raptor's gimbal block
    /// bolts here), "dome" (+Y). Thrust axis −Y (the engine's exhaust when centred).
    static func raptorMount(puckRadius: Double = 0.95, height: Double = 0.55, strutRadius: Double = 3.2) -> PartTemplate {
        let m = 3_400.0
        return PartTemplate(id: "raptorMount", name: "Raptor Thrust Mount", kind: .engineMount, mesh: "raptorMount",
                            params: ["puckRadius": puckRadius, "height": height, "strutRadius": strutRadius],
                            massKg: m, com: DVec3(0, height * 0.6, 0), inertia: InertiaTensor.diagonal(DVec3(m * 1.2, m * 2.0, m * 1.2)),
                            nodes: [AttachNode(id: "engine", position: .zero, direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "dome", position: DVec3(0, height, 0), direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))],
                            thrustAxis: DVec3(0, -1, 0))
    }

    /// The engine itself as an assembly part (mass + node); its mesh and physics are RaptorMesh / RaptorSim.
    static func raptorEngine(_ def: PartDefinition = EngineModel.raptor3.def) -> PartTemplate {
        let h = def.heightM
        return PartTemplate(id: def.id, name: def.name, kind: .engine, mesh: def.mesh, massKg: 1_600,
                            com: DVec3(0, -h * 0.38, 0), inertia: InertiaTensor.diagonal(DVec3(1_300, 450, 1_300)),
                            nodes: [AttachNode(id: "mount", position: .zero, direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))],
                            thrustAxis: DVec3(0, -1, 0), maxThrustN: def.thrustSeaLevelN, thrustOrigin: DVec3(0, -h, 0))
    }

    /// Small tubular fitting on a dome (vent, relief valve, pressurisation port). Part frame: origin on the dome
    /// surface, +Y along the tube. Node "base".
    static func domeFitting(length: Double = 0.7, radius: Double = 0.11, vent: Bool = false) -> PartTemplate {
        PartTemplate(id: vent ? "ventStack" : "domeFitting", name: vent ? "Vent Stack" : "Dome Fitting", kind: .domeFitting, mesh: "domeFitting",
                     params: ["length": length, "radius": radius, "vent": vent ? 1 : 0], massKg: 18, com: DVec3(0, length / 2, 0),
                     nodes: [AttachNode(id: "base", position: .zero, direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                             AttachNode(id: "outlet", position: DVec3(0, length, 0), direction: DVec3(0, 1, 0))])
    }

    /// Round porthole / access hatch with a bolted frame. Part frame: origin on the hull, +Z outward.
    static func hatch(radius: Double = 0.55) -> PartTemplate {
        PartTemplate(id: "hatch", name: "Access Hatch", kind: .hatch, mesh: "hatch", params: ["radius": radius], massKg: 85,
                     com: DVec3(0, 0, 0.04), nodes: [AttachNode(id: "hull", position: .zero, direction: DVec3(0, 0, -1))])
    }

    /// Avionics / COPV / N₂ bottle bay inside the forward barrel (mass only; no mesh).
    static func equipment(mass: Double, radius: Double) -> PartTemplate {
        PartTemplate(id: "equipment", name: "Avionics & N₂ Bottles", kind: .equipment, mesh: "", massKg: mass,
                     inertia: InertiaTensor.diagonal(DVec3(mass * radius * radius / 3, mass * radius * radius / 2, mass * radius * radius / 3)))
    }

    /// RCS N₂ COPV (RCSGas): carbon-overwrapped capsule, Ø d × length l, part frame origin at its base, +Y along it.
    /// Dry mass only; the gas is the segment's n2 (FlightSegment), carried at the tank's centre.
    static func copvTank(diameter d: Double, length l: Double) -> PartTemplate {
        let v: Double = RCSGas.capsuleVolume(diameter: d, length: l)
        let m: Double = RCSGas.copvDryMass(volume: v)
        let r: Double = d / 2
        let I = InertiaTensor.diagonal(DVec3(m * (r * r / 2 + l * l / 12), m * r * r, m * (r * r / 2 + l * l / 12)))
        return PartTemplate(id: "copv", name: "RCS Tank (N₂ COPV)", kind: .equipment, mesh: "copv", params: ["diameter": d, "length": l],
                            massKg: m, com: DVec3(0, l / 2, 0), inertia: I)
    }

    /// Steel ballast ring (test article). Part frame: ring centre, +Y up.
    static func ballastRing(mass: Double, radius: Double, height: Double = 0.5) -> PartTemplate {
        PartTemplate(id: "ballast", name: "Ballast Ring", kind: .ballast, mesh: "ballast", params: ["radius": radius, "height": height],
                     massKg: mass, inertia: InertiaTensor.diagonal(DVec3(mass * radius * radius / 2, mass * radius * radius, mass * radius * radius / 2)))
    }

    // MARK: multi-stage launch vehicle parts (TSR). Same conventions: part frame origin at the bottom centre, +Y up.

    /// Vacuum Raptor (big bell). Part frame: origin at the gimbal-block top, nozzle down to y = −height.
    static func raptorVacEngine(_ def: PartDefinition, mass: Double = 2_100) -> PartTemplate {
        let h = def.heightM
        let I = InertiaTensor.diagonal(DVec3(mass * (h * h / 12 + 0.4), mass * 0.8, mass * (h * h / 12 + 0.4)))
        return PartTemplate(id: def.id, name: def.name, kind: .engine, mesh: def.mesh, massKg: mass,
                            com: DVec3(0, -h * 0.42, 0), inertia: I,
                            nodes: [AttachNode(id: "mount", position: .zero, direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))],
                            thrustAxis: DVec3(0, -1, 0), maxThrustN: def.thrustSeaLevelN, thrustOrigin: DVec3(0, -h, 0))
    }

    /// Engine thrust structure (octaweb / thrust puck), modelled as a disc of `radius`, `height`.
    static func thrustStructure(mass m: Double, radius r: Double, height h: Double) -> PartTemplate {
        let I = InertiaTensor.diagonal(DVec3(m * (r * r / 4 + h * h / 12), m * r * r / 2, m * (r * r / 4 + h * h / 12)))
        return PartTemplate(id: "thrustStructure", name: "Thrust Structure", kind: .thrustStructure, mesh: "", massKg: m,
                            com: DVec3(0, h / 2, 0), inertia: I)
    }

    /// Stainless interstage shell (stays with the booster, covers the upper-stage nozzle).
    static func interstage(radius r: Double, height h: Double, wall: Double = 0.005) -> PartTemplate {
        let m = 2 * Double.pi * r * h * wall * steelDensity * 1.25
        let I = InertiaTensor.diagonal(DVec3(m * (r * r / 2 + h * h / 12), m * r * r, m * (r * r / 2 + h * h / 12)))
        return PartTemplate(id: "interstage", name: "Stainless Interstage", kind: .interstage, mesh: "interstage",
                            params: ["radius": r, "height": h], massKg: m, com: DVec3(0, h / 2, 0), inertia: I,
                            nodes: [AttachNode(id: "bottom", position: .zero, direction: DVec3(0, -1, 0), up: DVec3(0, 0, 1)),
                                    AttachNode(id: "top", position: DVec3(0, h, 0), direction: DVec3(0, 1, 0), up: DVec3(0, 0, 1))])
    }

    /// Conical payload adapter on top of the upper stage.
    static func payloadAdapter(mass m: Double, radius r: Double, height h: Double) -> PartTemplate {
        let I = InertiaTensor.diagonal(DVec3(m * (r * r / 2 + h * h / 12), m * r * r, m * (r * r / 2 + h * h / 12)))
        return PartTemplate(id: "payloadAdapter", name: "Payload Adapter", kind: .payloadAdapter, mesh: "payloadAdapter",
                            massKg: m, com: DVec3(0, h / 2, 0), inertia: I)
    }

    /// The banana: real-banana size, satellite mass. Part frame: origin at its lower end, standing on +Y.
    static func bananaPayload(mass m: Double, length l: Double) -> PartTemplate {
        let rr = 0.018
        let I = InertiaTensor.diagonal(DVec3(m * (l * l / 12 + rr * rr / 4), m * rr * rr / 2, m * (l * l / 12 + rr * rr / 4)))
        return PartTemplate(id: "banana", name: "Banana Payload", kind: .payload, mesh: "banana", massKg: m,
                            com: DVec3(0, l / 2, 0), inertia: I)
    }

    /// One stainless clamshell fairing half (the +X half; mount the other rotated π about +Y). Part frame: origin at
    /// the fairing base centre on the vehicle axis. Straight barrel `cylinder` m, then an ogive `nose` m.
    /// Node "hinge" = the outer base edge it swings open about.
    static func fairingHalf(radius r: Double, cylinder lc: Double, nose ln: Double, wall: Double = 0.0025) -> PartTemplate {
        let aCyl = Double.pi * r * lc
        let aNose = Double.pi * r * sqrt(r * r + ln * ln) / 2 * 1.1
        let m = (aCyl + aNose) * wall * steelDensity * 1.25
        let cy = (aCyl * lc / 2 + aNose * (lc + ln / 3)) / (aCyl + aNose)
        let cx = 2 * r / Double.pi * 0.9
        let lt = lc + ln
        let I = InertiaTensor.diagonal(DVec3(m * (r * r * 0.5 + lt * lt / 12), m * r * r * 0.67, m * (r * r * 0.5 + lt * lt / 12)))
        return PartTemplate(id: "fairingHalf", name: "Stainless Fairing Half", kind: .fairingHalf, mesh: "fairingHalf",
                            params: ["radius": r, "cylinder": lc, "nose": ln], massKg: m, com: DVec3(cx, cy, 0), inertia: I,
                            nodes: [AttachNode(id: "hinge", position: DVec3(r, 0, 0), direction: DVec3(1, 0, 0), up: DVec3(0, 1, 0))])
    }

    /// Every template the library offers (editor palette later). Parametric ones are listed at TV-1 defaults.
    static var catalog: [PartTemplate] {
        [tankBarrel(radius: 4.5, height: 9), dome(radius: 4.5, height: 3.2), aftSkirt(bottomRadius: 3.6, topRadius: 4.5, height: 2),
         landingLeg(footOut: 3, footDown: 13.6, braceDown: 9.4, braceIn: 0.65), rcsThruster(), rcsPod(), raptorMount(), raptorEngine(),
         domeFitting(), domeFitting(vent: true), hatch()]
    }
}
