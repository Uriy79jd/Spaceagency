// CraftInterior.swift — parts mounted INSIDE propellant tanks (Ren 2026-12-08: "real Starship and Falcon put their
// COPVs inside the tanks"). One generic rule set for the builder (snap / fit / collisions), the craft's mass and
// propellant volume (Craft.syncInterior) and the flight plan (CraftFlight: interior parts add mass at their position,
// no aero / hull / impact exposure, hidden in flight).
//  - Which parts may go inside: CraftPartKind.mountsInside (whitelist: RCS tank / COPV; add a kind there).
//  - Which parts host them: CraftPartKind.hostsInterior (propellant tanks).
//  - Where: CraftAttach.interior(y:offset:theta:) in the tank's frame, upright, kept inside the liquid radius and the
//    barrel, on one side of the common bulkhead (a COPV can't straddle the LOX / fuel dome), clear of the other
//    interior parts of the same tank.
//  - Cost: the part's outer envelope comes out of the oxidiser / fuel volume it sits in (CraftPart.displacedOx /
//    displacedFuel); its N₂ feeds the stage's RCS exactly like a surface-mounted tank.
// Foundation + simd only.

import Foundation
import simd

extension CraftPartKind {
    /// Parts that can be mounted inside a propellant tank. Generic: adding a kind here is all the rule needs
    /// (avionics / batteries would join once they exist as parts).
    static let interiorMountable: Set<CraftPartKind> = [.rcsTank]
    var mountsInside: Bool { CraftPartKind.interiorMountable.contains(self) }
    /// Parts that can hold interior parts.
    var hostsInterior: Bool { self == .tank }
}

enum CraftInterior {
    /// Clearance to the tank's inner wall and to the barrel ends (domes, m).
    static let wallGap = 0.06
    /// Clearance to the common bulkhead between the oxidiser and the fuel tank (m).
    static let bulkheadGap = 0.12
    /// Clearance between two interior parts (m).
    static let partGap = 0.05

    /// A position inside a tank: centre height, axis offset, angle (host frame).
    struct Spot: Equatable {
        var y: Double
        var offset: Double
        var theta: Double
    }

    static func innerRadius(_ host: CraftPart) -> Double { max(host.radius - 0.02, 0.2) }
    /// Barrel (propellant) span in the host frame.
    static func barrelLo(_ host: CraftPart) -> Double { host.aftSkirt }
    static func barrelHi(_ host: CraftPart) -> Double { host.aftSkirt + host.height }
    /// Common bulkhead height (oxidiser below, fuel above; CraftFlightPlan.tankPair splits the barrel the same way).
    static func bulkheadY(_ host: CraftPart) -> Double {
        let vf: Double = host.propellant.oxVolumeFraction
        return host.aftSkirt + host.height * vf
    }
    static func halfHeight(_ p: CraftPart) -> Double { 0.5 * (p.topY - p.bottomY) }
    /// Largest axis offset that keeps the part off the inner wall (0 = only fits on the axis).
    static func maxOffset(_ p: CraftPart, in host: CraftPart) -> Double {
        max(innerRadius(host) - p.outerRadius - wallGap, 0)
    }
    /// The part fits through the tank at all (radius) and along the barrel (height).
    static func fits(_ p: CraftPart, in host: CraftPart) -> Bool {
        let radial: Bool = p.outerRadius + wallGap <= innerRadius(host)
        let axial: Bool = 2 * halfHeight(p) + 2 * wallGap <= host.height
        return radial && axial
    }

    /// Outer envelope volume (m³) a part takes out of the liquid: capsule COPVs, upright cylinders otherwise.
    static func displacedVolume(_ p: CraftPart) -> Double {
        let r: Double = max(p.outerRadius, 0.01)
        let h: Double = max(p.topY - p.bottomY, 0.01)
        if p.kind == .rcsTank {
            let barrel: Double = max(h - 2 * r, 0)
            let ends: Double = 4.0 / 3.0 * Double.pi * r * r * r
            return Double.pi * r * r * barrel + ends
        }
        return Double.pi * r * r * h
    }

    /// Clamp a requested spot into the tank: inside the liquid radius, inside the barrel and on the side of the common
    /// bulkhead its centre is on (the other side when that one is too short). Best effort when it doesn't fit.
    static func fit(_ p: CraftPart, in host: CraftPart, _ s: Spot) -> Spot {
        let half: Double = halfHeight(p)
        let lo: Double = barrelLo(host) + half + wallGap
        let hi: Double = barrelHi(host) - half - wallGap
        var out = s
        out.offset = min(max(s.offset, 0), maxOffset(p, in: host))
        if lo > hi {
            out.y = 0.5 * (barrelLo(host) + barrelHi(host))
            return out
        }
        let b: Double = bulkheadY(host)
        let oxHi: Double = b - half - bulkheadGap
        let fuLo: Double = b + half + bulkheadGap
        let oxOK: Bool = oxHi >= lo
        let fuOK: Bool = hi >= fuLo
        var y: Double = min(max(s.y, lo), hi)
        if oxOK && (y < b || !fuOK) {
            y = min(y, oxHi)
        } else if fuOK {
            y = max(y, fuLo)
        }
        out.y = y
        return out
    }

    /// Axis point (x, z) of a spot.
    static func axis(_ s: Spot) -> SIMD2<Double> { SIMD2(s.offset * cos(s.theta), s.offset * sin(s.theta)) }

    /// Two upright interior parts overlap (cylinder envelopes + partGap).
    static func overlaps(_ a: CraftPart, _ sa: Spot, _ b: CraftPart, _ sb: Spot) -> Bool {
        let d: Double = simd_length(axis(sa) - axis(sb))
        let radial: Bool = d < a.outerRadius + b.outerRadius + partGap
        let dy: Double = abs(sa.y - sb.y)
        let axial: Bool = dy < halfHeight(a) + halfHeight(b) + partGap
        return radial && axial
    }

    /// Fraction of [y0, y1] inside [lo, hi].
    static func overlapFraction(_ y0: Double, _ y1: Double, _ lo: Double, _ hi: Double) -> Double {
        let len: Double = max(y1 - y0, 1e-6)
        let o: Double = min(y1, hi) - max(y0, lo)
        return max(o, 0) / len
    }
}

extension Craft {
    /// Parts mounted inside `host`.
    func interiorParts(of host: Int) -> [CraftPart] {
        parts.filter { $0.parent == host && $0.isInterior }
    }

    /// Spot of an interior part (nil = not interior).
    static func spot(_ p: CraftPart) -> CraftInterior.Spot? {
        if case .interior(let y, let off, let th) = p.attach { return CraftInterior.Spot(y: y, offset: off, theta: th) }
        return nil
    }

    /// The nearest free spot to `want` for part `p` inside `host`: fitted into the tank, then slid up / down past the
    /// interior parts it would hit (excluding `ex`). nil = no room there.
    func resolveInterior(_ p: CraftPart, in host: CraftPart, want: CraftInterior.Spot, excluding ex: Set<Int>) -> CraftInterior.Spot? {
        guard CraftInterior.fits(p, in: host) else { return nil }
        let others: [(CraftPart, CraftInterior.Spot)] = interiorParts(of: host.id).compactMap { o in
            guard !ex.contains(o.id), let s = Craft.spot(o) else { return nil }
            return (o, s)
        }
        func free(_ s: CraftInterior.Spot) -> Bool {
            for (o, so) in others where CraftInterior.overlaps(p, s, o, so) { return false }
            return true
        }
        let first = CraftInterior.fit(p, in: host, want)
        if free(first) { return first }
        // slide along the axis: just above / below each part in the way
        var best: (CraftInterior.Spot, Double)? = nil
        let hp: Double = CraftInterior.halfHeight(p)
        for (o, so) in others {
            let ho: Double = CraftInterior.halfHeight(o)
            let step: Double = ho + hp + CraftInterior.partGap + 0.01
            for y in [so.y + step, so.y - step] {
                var s = first
                s.y = y
                let f = CraftInterior.fit(p, in: host, s)
                guard abs(f.y - y) < 1e-6, free(f) else { continue }
                let d: Double = abs(f.y - want.y)
                if best == nil || d < best!.1 { best = (f, d) }
            }
        }
        return best?.0
    }

    /// Keeps interior mounting consistent after any edit (and on decode): an interior attach on a part that can't go
    /// inside (or a parent that can't hold it) falls back to the parent's skin; interior parts are fitted into their
    /// tank (resized tanks keep them inside); each tank's displaced oxidiser / fuel volume is recomputed.
    mutating func syncInterior() {
        var hosts: [Int: Int] = [:]
        for (i, p) in parts.enumerated() { hosts[p.id] = i }
        var dOx: [Int: Double] = [:]
        var dFu: [Int: Double] = [:]
        for i in parts.indices {
            guard let s = Craft.spot(parts[i]) else { continue }
            let p = parts[i]
            guard let pid = p.parent, let hi = hosts[pid], parts[hi].kind.hostsInterior, p.kind.mountsInside else {
                parts[i].attach = .surface(theta: s.theta, y: s.y)
                continue
            }
            let host = parts[hi]
            let f = CraftInterior.fit(p, in: host, s)
            if f != s { parts[i].attach = .interior(y: f.y, offset: f.offset, theta: f.theta) }
            let half: Double = CraftInterior.halfHeight(p)
            let v: Double = CraftInterior.displacedVolume(p)
            let b: Double = CraftInterior.bulkheadY(host)
            let y0: Double = f.y - half, y1: Double = f.y + half
            let fo: Double = CraftInterior.overlapFraction(y0, y1, CraftInterior.barrelLo(host), b)
            let ff: Double = CraftInterior.overlapFraction(y0, y1, b, CraftInterior.barrelHi(host))
            dOx[pid, default: 0] += v * fo
            dFu[pid, default: 0] += v * ff
        }
        for i in parts.indices {
            let id = parts[i].id
            let o: Double? = (dOx[id] ?? 0) > 0 ? dOx[id] : nil
            let u: Double? = (dFu[id] ?? 0) > 0 ? dFu[id] : nil
            if parts[i].displacedOx != o { parts[i].displacedOx = o }
            if parts[i].displacedFuel != u { parts[i].displacedFuel = u }
        }
    }

    /// The tank an interior part sits in (nil = not interior).
    func interiorHost(of id: Int) -> Int? {
        guard let p = part(id), p.isInterior else { return nil }
        return p.parent
    }
}

extension Craft {
    /// TSR preset: a default N₂ COPV (RCSGas size, full) inside `host`'s oxidiser tank, against the wall at θ = 0,
    /// its top 0.5 m under the common bulkhead clearance. Same gas mass as the old skin-mounted one.
    mutating func addInteriorCOPV(host: Int) {
        guard let h = part(host) else { return }
        let copv = Craft.template(.rcsTank)
        let half: Double = CraftInterior.halfHeight(copv)
        let y: Double = CraftInterior.bulkheadY(h) - CraftInterior.bulkheadGap - half - 0.5
        let off: Double = CraftInterior.maxOffset(copv, in: h)
        var p = copv
        p.parent = host
        p.attach = .interior(y: y, offset: off, theta: 0)
        add(p)
    }
}
