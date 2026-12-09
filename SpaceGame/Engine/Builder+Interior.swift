// Builder+Interior.swift — mounting parts INSIDE propellant tanks in the builder (Ren 2026-12-08).
// How it plays: zoom the camera into a tank (or close enough that the near plane cuts its hull). The hull fades to a
// glassy accent-cyan x-ray shell (eased, no pop), a toast + INSIDE TANK chip say interior placement is unlocked, and
// an interior-mountable part (CraftPartKind.mountsInside: the RCS tank / COPV) dragged or quick-added there snaps to
// the tank's inner wall (the wall the finger points at, 15° steps) or onto its axis (finger near the centre line),
// kept inside the liquid radius, the barrel and one side of the common bulkhead, sliding past other interior parts.
// From outside, parts snap to the surface as before. A selected interior part keeps its tank see-through, so it can
// be moved (drag it, or roll ±15° around the wall), copied and deleted like any part.
// Rules (fit, collisions, displaced volume): Physics/CraftInterior.swift. Draw: CraftDraw.xray → Renderer x-ray pass.
// Foundation + simd only.

import Foundation
import simd

extension Builder {

    // MARK: camera → unlock + x-ray fade

    /// Per frame from the engine: the camera eye (world) and how far its near plane reaches from the eye (m).
    func updateInteriorCamera(eye: DVec3, nearReach: Double, dt: Double) {
        let e: DVec3 = eye - origin
        var inside: (id: Int, dist: Double)? = nil
        var target: [Int: Double] = [:]
        var eyeLocal: DVec3? = nil
        for p in craft.parts where p.kind.hostsInterior {
            guard let pose = poses[p.id] else { continue }
            let l: DVec3 = pose.inverse.point(e)
            let rr: Double = simd_length(SIMD2<Double>(l.x, l.z))
            let dr: Double = max(rr - p.radius, 0)
            let below: Double = CraftInterior.barrelLo(p) - l.y
            let above: Double = l.y - CraftInterior.barrelHi(p)
            let dy: Double = max(max(below, above), 0)
            let dist: Double = (dr * dr + dy * dy).squareRoot()      // 0 = the eye is inside the barrel
            // the hull fades over the last 1.5 m before the near plane reaches it (no pop on the way in)
            let k: Double = 1 - Builder.smooth01((dist - nearReach) / 1.5)
            if k > 0.001 { target[p.id] = k }
            if dist <= nearReach, inside == nil || dist < inside!.dist {
                inside = (p.id, dist)
                eyeLocal = l
            }
        }
        // a selected interior part, or one being placed / moved inside, keeps its tank see-through
        for id in selection {
            if let h = craft.interiorHost(of: id) { target[h] = 1 }
        }
        if let dr = drag {
            if let t = dr.target, case .interior = t.attach { target[t.parent] = 1 }
            if !dr.isNew, let head = dr.ids.first, let h = craft.interiorHost(of: head) { target[h] = 1 }
        }
        let k: Double = 1 - exp(-dt * 7)
        var next: [Int: Double] = [:]
        for id in Set(xray.keys).union(target.keys) {
            let cur: Double = xray[id] ?? 0
            let goal: Double = target[id] ?? 0
            var v: Double = cur + (goal - cur) * k
            if abs(goal - v) < 0.004 { v = goal }
            if v > 0 { next[id] = v }
        }
        xray = next
        let was = interiorTank
        interiorTank = inside?.id
        interiorEye = eyeLocal
        if interiorTank != nil && interiorTank != was {
            say("Inside the tank: RCS tanks mount on its wall or axis")
        }
    }

    static func smooth01(_ x: Double) -> Double {
        let t: Double = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: picking

    /// Interior parts of see-through tanks under the ray (nearest), before the normal pick.
    func pickInterior(_ ray: Ray, excluding ex: Set<Int>) -> (id: Int, t: Double, point: DVec3)? {
        var best: (Int, Double)? = nil
        for p in craft.parts where p.isInterior && !ex.contains(p.id) {
            guard let h = p.parent, (xray[h] ?? 0) > 0.5, let w = worldPose(p.id) else { continue }
            let a: DVec3 = w.point(DVec3(0, p.bottomY, 0))
            let b: DVec3 = w.point(DVec3(0, p.topY, 0))
            let r: Double = p.outerRadius + 0.08                            // a little forgiving: small parts
            if let t = rayCappedCylinder(ray.origin, ray.direction, a, b, r), best == nil || t < best!.1 { best = (p.id, t) }
        }
        guard let b = best else { return nil }
        return (b.0, b.1, ray.origin + ray.direction * b.1)
    }

    // MARK: snapping

    /// Interior snap for a dragged part. `applies` = the interior rule owns this drag (the camera is inside a tank,
    /// or a part already inside is moved and the finger is on its tank); `target` nil then = no room there.
    func interiorTarget(_ dr: Drag, ray: Ray, part hp: CraftPart) -> (applies: Bool, target: (parent: Int, attach: CraftAttach)?) {
        guard hp.kind.mountsInside else { return (false, nil) }
        let ex: Set<Int> = dr.isNew ? [] : Set(dr.ids)
        var hosts: [(id: Int, inside: Bool)] = []
        if let t = interiorTank, !ex.contains(t) { hosts.append((t, true)) }
        if !dr.isNew, let head = dr.ids.first, let h = craft.interiorHost(of: head), h != interiorTank { hosts.append((h, false)) }
        if hosts.isEmpty { return (false, nil) }
        var best: (host: Int, spot: CraftInterior.Spot, t: Double)? = nil
        var aimed = false
        for (hid, inside) in hosts {
            guard let host = craft.part(hid), let pose = poses[hid] else { continue }
            let o: DVec3 = pose.inverse.point(ray.origin - origin)
            let d: DVec3 = simd_act(pose.rotation.inverse, ray.direction)
            guard let aim = aimSpot(o, d, host: host, part: hp, inside: inside) else { continue }
            aimed = true
            guard let s = craft.resolveInterior(hp, in: host, want: aim.want, excluding: ex) else { continue }
            if best == nil || aim.t < best!.t { best = (hid, s, aim.t) }
        }
        if let b = best {
            return (true, (b.host, .interior(y: b.spot.y, offset: b.spot.offset, theta: b.spot.theta)))
        }
        // camera inside a tank: interior only (nil = no room / pointing at nothing); moving one from outside with the
        // finger off its tank: the normal search (skin, other parts)
        return (interiorTank != nil || aimed, nil)
    }

    /// Where the finger ray asks for inside a tank (host frame): the inner wall it meets (the far wall from inside,
    /// the near one from outside), or the axis when it passes close to the centre line. Grid mode: wall or axis,
    /// 15° / 0.25 m steps; free mode: any offset.
    private func aimSpot(_ o: DVec3, _ d: DVec3, host: CraftPart, part: CraftPart, inside: Bool) -> (want: CraftInterior.Spot, t: Double)? {
        let R: Double = CraftInterior.innerRadius(host)
        let a: Double = d.x * d.x + d.z * d.z
        guard a > 1e-8 else { return nil }
        let b: Double = o.x * d.x + o.z * d.z
        let c: Double = o.x * o.x + o.z * o.z - R * R
        let disc: Double = b * b - a * c
        guard disc >= 0 else { return nil }
        let sq: Double = disc.squareRoot()
        let tw: Double = c < 0 ? (-b + sq) / a : (-b - sq) / a
        guard tw > 0 else { return nil }
        let w: DVec3 = o + d * tw
        if !inside && (w.y < host.bottomY - 0.5 || w.y > host.topY + 0.5) { return nil }
        let theta: Double = atan2(w.z, w.x)
        // closest approach of the ray to the tank axis
        let ta: Double = max(-b / a, 0)
        let pa: DVec3 = o + d * ta
        let ca: Double = simd_length(SIMD2<Double>(pa.x, pa.z))
        let maxOff: Double = CraftInterior.maxOffset(part, in: host)
        var s: CraftInterior.Spot
        if gridSnap {
            let axisReach: Double = max(0.3 * R, 1.2 * part.outerRadius)
            if ta > 0 && ca < axisReach {
                s = CraftInterior.Spot(y: pa.y, offset: 0, theta: theta)
            } else {
                let step: Double = Double.pi / 12
                s = CraftInterior.Spot(y: w.y, offset: maxOff, theta: (theta / step).rounded() * step)
            }
            s.y = (s.y / 0.25).rounded() * 0.25
        } else if ta > 0 && ca < maxOff {
            s = CraftInterior.Spot(y: pa.y, offset: ca, theta: atan2(pa.z, pa.x))
        } else {
            s = CraftInterior.Spot(y: w.y, offset: maxOff, theta: theta)
        }
        return (s, tw)
    }

    /// Radial symmetry for a part dropped inside a tank: `want` copies around the axis when they all fit (no overlap
    /// with each other or the tank's other parts), else one (toast).
    func interiorSymmetry(_ p: CraftPart, host: Int, spot: CraftInterior.Spot, want n: Int, excluding ex: Set<Int>) -> Int {
        guard n > 1, spot.offset > 0.01, let h = craft.part(host) else { return 1 }
        var spots: [CraftInterior.Spot] = []
        for k in 0..<n {
            var s = spot
            s.theta += Double(k) * 2 * Double.pi / Double(n)
            spots.append(s)
        }
        var ok = true
        for i in 0..<n {
            for j in (i + 1)..<n where CraftInterior.overlaps(p, spots[i], p, spots[j]) { ok = false }
        }
        for s in spots.dropFirst() where ok {
            if craft.resolveInterior(p, in: h, want: s, excluding: ex) != s { ok = false }
        }
        if !ok { say("No room for \(n) inside: placed one") }
        return ok ? n : 1
    }

    /// Interior snap points while dragging (world): the axis and 12 wall stations at the part's height; `on` = target.
    func interiorMarkers(_ dr: Drag, part hp: CraftPart) -> [(id: String, world: DVec3, on: Bool)]? {
        guard hp.kind.mountsInside else { return nil }
        var hid: Int? = interiorTank
        if hid == nil, !dr.isNew, let head = dr.ids.first { hid = craft.interiorHost(of: head) }
        guard let h = hid, let host = craft.part(h), let pose = poses[h] else { return nil }
        var spot: CraftInterior.Spot? = nil
        if let t = dr.target, t.parent == h, case .interior(let y, let off, let th) = t.attach {
            spot = CraftInterior.Spot(y: y, offset: off, theta: th)
        }
        let half: Double = CraftInterior.halfHeight(hp)
        let y: Double = spot?.y ?? (CraftInterior.bulkheadY(host) - CraftInterior.bulkheadGap - half - 0.5)
        let maxOff: Double = CraftInterior.maxOffset(hp, in: host)
        let o = origin
        var out: [(String, DVec3, Bool)] = []
        let onAxis: Bool = spot.map { $0.offset < 0.01 } ?? false
        out.append(("ia\(h)", o + pose.point(DVec3(0, y, 0)), onAxis))
        for k in 0..<12 {
            let th: Double = Double(k) * Double.pi / 6
            var on = false
            if let s = spot, s.offset > 0.01 {
                let dth: Double = atan2(sin(s.theta - th), cos(s.theta - th))
                on = abs(dth) < Double.pi / 12
            }
            let p = DVec3(maxOff * cos(th), y, maxOff * sin(th))
            out.append(("iw\(h)_\(k)", o + pose.point(p), on))
        }
        return out
    }

    // MARK: edits

    /// Quick add (tray tap) with the camera inside a tank: on the wall the camera looks at, under the bulkhead.
    func quickAddInterior(_ p: CraftPart) -> Bool {
        guard let hid = interiorTank, let host = craft.part(hid) else { return false }
        guard CraftInterior.fits(p, in: host) else { say("Too big to fit inside this tank"); return false }
        var theta = 0.0
        if let e = interiorEye, simd_length(SIMD2<Double>(e.x, e.z)) > 0.2 { theta = atan2(-e.z, -e.x) }
        let step: Double = Double.pi / 12
        if gridSnap { theta = (theta / step).rounded() * step }
        let half: Double = CraftInterior.halfHeight(p)
        let y: Double = CraftInterior.bulkheadY(host) - CraftInterior.bulkheadGap - half - 0.5
        let want = CraftInterior.Spot(y: y, offset: CraftInterior.maxOffset(p, in: host), theta: theta)
        guard let s = craft.resolveInterior(p, in: host, want: want, excluding: []) else { say("No room inside this tank"); return false }
        let n: Int = interiorSymmetry(p, host: hid, spot: s, want: symmetry, excluding: [])
        attachNew(p, parent: hid, attach: .interior(y: s.y, offset: s.offset, theta: s.theta), symmetryN: n)
        return true
    }

    /// Roll / walk an interior part around the tank wall (`turn` rad) or along the axis (`dy` m), sliding past others.
    @discardableResult
    func moveInterior(_ id: Int, turn: Double = 0, dy: Double = 0, axis: Bool? = nil) -> Bool {
        guard let p = craft.part(id), let s0 = Craft.spot(p), let hid = p.parent, let host = craft.part(hid) else { return false }
        var want = s0
        want.theta += turn
        want.y += dy
        if let ax = axis { want.offset = ax ? 0 : CraftInterior.maxOffset(p, in: host) }
        guard let s = craft.resolveInterior(p, in: host, want: want, excluding: [id]) else { return false }
        guard let i = craft.index(id) else { return false }
        craft.parts[i].attach = .interior(y: s.y, offset: s.offset, theta: s.theta)
        craft.syncInterior()
        return true
    }

    /// Inspector: put the selected interior part on the tank axis / against the wall.
    func setInteriorAxis(_ onAxis: Bool) {
        guard let s = selected, craft.part(s)?.isInterior == true else { return }
        pushUndo()
        if moveInterior(s, axis: onAxis) { commit(onAxis ? "On the tank axis" : "Against the tank wall") } else {
            undoStack.removeLast()
            say("No room there inside the tank")
        }
    }

    /// Inspector: nudge the selected interior part up / down the tank.
    func nudgeInterior(_ dy: Double) {
        guard let s = selected, craft.part(s)?.isInterior == true else { return }
        pushUndo()
        if moveInterior(s, dy: dy) { commit() } else { undoStack.removeLast(); say("No room there inside the tank") }
    }

    /// Copy of an interior part a quarter turn around the wall (or the nearest free spot); false = no room.
    func duplicateInterior(_ id: Int) -> Bool {
        guard let p = craft.part(id), let s0 = Craft.spot(p), let hid = p.parent, let host = craft.part(hid) else { return false }
        var want = s0
        want.theta += Double.pi / 2
        if want.offset < 0.01 { want.y += 2 * CraftInterior.halfHeight(p) + CraftInterior.partGap + 0.05 }
        guard let s = craft.resolveInterior(p, in: host, want: want, excluding: []) else {
            say("No room for a copy inside the tank")
            return false
        }
        if let nid = craft.cloneSubtree(id, parent: hid, attach: .interior(y: s.y, offset: s.offset, theta: s.theta), symmetryGroup: nil) {
            selected = nid
            refresh()
            weldAt(nid)
        }
        return true
    }

    // MARK: UI

    /// Interior fields of the UI snapshot.
    func fillInteriorUI(_ u: inout BuilderUIState) {
        if let t = interiorTank, let host = craft.part(t) {
            u.insideTank = "\(host.propellant.name) tank"
        }
        guard let s = selected, let p = craft.part(s) else { return }
        if p.kind.mountsInside, let sp = Craft.spot(p), let hid = p.parent, let host = craft.part(hid) {
            let b: Double = CraftInterior.bulkheadY(host)
            let ox: Bool = sp.y < b
            let side: String = ox ? host.propellant.oxSubstanceName : host.propellant.fuelName
            u.interiorSide = side + " tank"
            u.interiorOnAxis = sp.offset < 0.01
            let rho: Double = ox ? host.propellant.oxDensity : host.propellant.fuelDensity
            u.interiorDisplacedKg = CraftInterior.displacedVolume(p) * rho
        }
        if p.kind.hostsInterior {
            u.tankInteriorCount = craft.interiorParts(of: s).count
            let dOx: Double = (p.displacedOx ?? 0) * p.propellant.oxDensity
            let dFu: Double = (p.displacedFuel ?? 0) * p.propellant.fuelDensity
            u.tankDisplacedKg = dOx + dFu
        }
    }
}

extension Propellant {
    /// Oxidiser name for the builder's interior readouts ("LOX").
    var oxSubstanceName: String { "LOX" }
}
