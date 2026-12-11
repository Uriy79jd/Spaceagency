// Builder+Placement.swift — putting parts on the craft: tray quick-add (KSP-style next free node), drag & snap
// (tray carry-in and moving existing parts: attach-target search, snapped pose, drop / cancel, node markers) and
// the weld flash on attach.
// Depends on: Craft / CraftAttach (Physics/Craft.swift), Builder state (Builder.swift), Ray (Camera.swift).
// Moved verbatim from Builder.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension Builder {

    // MARK: tray: add a part (tap = auto-place, drag = carry in)

    /// Tap on a tray item: attach it somewhere sensible (KSP-style "next free node"): engines under the selected /
    /// lowest tank, RCS around the selected / top tank with 4-way symmetry, stack parts on the selected part's top
    /// node or the topmost free top node; an empty floor makes it the root.
    func quickAdd(_ kind: CraftPartKind, engine: EngineModel = .raptor3, rcsStyle: RCSStyle? = nil) {
        var p = Craft.template(kind, engine: engine)
        if kind == .rcs { p.rcsStyle = rcsStyle }
        pushUndo()
        if craft.parts.isEmpty {
            if kind == .engine { say("Start with a tank, then add engines under it"); undoStack.removeLast(); return }
            let id = craft.add(p)
            selected = id
            weldAt(id)
            commit("\(kind.name) placed")
            return
        }
        // match the selected / root diameter for stack parts
        if let s = selected.flatMap({ craft.part($0) }) ?? craft.root, kind.resizableDiameter && !kind.flushMount && kind != .payload && kind != .rcsTank && s.kind != .engine && s.kind != .rcs {
            p.diameter = s.diameter
        }
        switch kind {
        case .engine:
            guard let tank = engineTarget() else { say("Add a tank first"); undoStack.removeLast(); return }
            p.propellant = craft.part(tank)?.propellant ?? .methalox
            p.engine = engine.switched(to: p.propellant)
            let taken = craft.children(tank).filter { if case .mount = $0.attach { return true }; return false }
            if taken.isEmpty {
                attachNew(p, parent: tank, attach: .mount(radius: 0, theta: 0), symmetryN: 1)
            } else {
                let tr = craft.part(tank)?.radius ?? 2.9
                let ringR: Double = max(min(tr * 0.68, tr - (p.engine?.def.exitDiameterM ?? 1.3) / 2 - 0.05), 0.5)
                attachNew(p, parent: tank, attach: .mount(radius: ringR, theta: 0), symmetryN: max(symmetry, 3))
            }
        case .rcs:
            guard let tank = selectedOr(.tank) else { say("Add a tank first"); undoStack.removeLast(); return }
            let t = craft.part(tank)!
            attachNew(p, parent: tank, attach: .surface(theta: Double.pi / 4, y: t.topY - 1.2), symmetryN: max(symmetry, 4))
        case .rcsTank:
            // on the skin of the selected (or topmost) tank, upright, like Juno's radial tanks; its stage's RCS draws on it
            guard let tank = selectedOr(.tank) else { say("Add a tank first"); undoStack.removeLast(); return }
            let t = craft.part(tank)!
            attachNew(p, parent: tank, attach: .surface(theta: 0, y: max(t.topY - 3.0, t.topY * 0.5)), symmetryN: max(symmetry, 1))
        case .gridFin:
            // four near the top of the selected / topmost tank, folded flat
            guard let tank = selectedOr(.tank) else { say("Add a tank first"); undoStack.removeLast(); return }
            let t = craft.part(tank)!
            attachNew(p, parent: tank, attach: .surface(theta: Double.pi / 4, y: t.topY - 0.8), symmetryN: max(symmetry, 4))
        case .landingLeg:
            // four at the bottom of the lowest tank (hinge near its base)
            guard let tank = engineTarget() else { say("Add a tank first"); undoStack.removeLast(); return }
            let t = craft.part(tank)!
            attachNew(p, parent: tank, attach: .surface(theta: 0, y: t.bottomY + 0.3), symmetryN: max(symmetry, 4))
        case .catchPin:
            // two, high on the lowest tank (above half its height so the tower can hold it upright)
            guard let tank = engineTarget() else { say("Add a tank first"); undoStack.removeLast(); return }
            let t = craft.part(tank)!
            attachNew(p, parent: tank, attach: .surface(theta: Double.pi / 2, y: t.topY - 1.5), symmetryN: max(symmetry, 2))
        case .window:
            guard let cab = selectedOr(.crewCabin) else { say("Add a crew cabin first, then drag windows onto it"); undoStack.removeLast(); return }
            let c = craft.part(cab)!
            attachNew(p, parent: cab, attach: .surface(theta: 0, y: min(c.topY - 1.2, c.topY * 0.7)), symmetryN: max(symmetry, 1))
        case .flap:
            // a pair at the edges of the tiled side (HeatShield.swift): aft flaps low on the selected / lowest tank,
            // forward flaps on a selected nose cone or cabin
            let host: Int?
            if let s = selected, let sp = craft.part(s), [.tank, .noseCone, .crewCabin].contains(sp.kind) { host = s } else { host = engineTarget() }
            guard let hid = host, let h = craft.part(hid) else { say("Add a tank first"); undoStack.removeLast(); return }
            let y: Double = h.kind == .tank ? h.bottomY + 0.6 : h.bottomY + 0.3
            p.height = min(p.height, max(h.topY - y - 0.2, 1.5))
            // curved hosts: keep the flap on the part of the skin that is still nearly vertical (it hinges straight)
            if h.kind == .noseCone { p.height = min(p.height, max(h.height * 0.3, 1.5)); p.diameter = min(p.diameter, 2.2) }
            if h.kind == .crewCabin { p.height = min(p.height, max(h.height * 0.75 - 0.3, 1.5)) }
            attachNew(p, parent: hid, attach: .surface(theta: flapTheta(on: hid), y: y), symmetryN: max(symmetry, 2))
        case .solarArray, .antenna:
            // on the selected part's side (a satellite bus, cabin or tank), arrays in pairs
            guard let s = selected.flatMap({ craft.part($0) }) ?? craft.root, s.kind != .engine, !s.kind.flushMount else {
                say("Select a bus, cabin or tank first"); undoStack.removeLast(); return
            }
            let pairs: Int = kind == .solarArray ? max(symmetry, 2) : 1
            attachNew(p, parent: s.id, attach: .surface(theta: kind == .antenna ? Double.pi / 4 : 0, y: (s.bottomY + s.topY) / 2), symmetryN: pairs)
        default:
            guard let node = freeTopNode() else { say("No free node: select a part with an open top"); undoStack.removeLast(); return }
            attachNew(p, parent: node, attach: .stackTop, symmetryN: 1)
        }
        commit("\(kind.name) attached")
    }

    private func selectedOr(_ kind: CraftPartKind) -> Int? {
        if let s = selected, craft.part(s)?.kind == kind { return s }
        // the topmost part of that kind
        var best: (Int, Double)? = nil
        for p in craft.parts where p.kind == kind {
            let y = poses[p.id]?.position.y ?? 0
            if best == nil || y > best!.1 { best = (p.id, y) }
        }
        return best?.0
    }

    /// Tank (or separator) the next engine hangs from: the selected one, else the lowest tank.
    private func engineTarget() -> Int? {
        if let s = selected, let p = craft.part(s), p.mountY != nil { return s }
        var best: (Int, Double)? = nil
        for p in craft.parts where p.kind == .tank {
            let y = poses[p.id]?.position.y ?? 0
            if best == nil || y < best!.1 { best = (p.id, y) }
        }
        return best?.0
    }

    func freeTopNode() -> Int? {
        let open = craft.openNodes(poses, excluding: []).filter { $0.top }
        if let s = selected, open.contains(where: { $0.part == s }) { return s }
        return open.max { $0.position.y < $1.position.y }?.part
    }

    /// Add a new part with optional radial symmetry (n copies around the parent's axis).
    @discardableResult
    private func attachNew(_ p: CraftPart, parent: Int, attach: CraftAttach, symmetryN n: Int) -> Int {
        var q = p
        q.parent = parent
        q.attach = attach
        var group: Int? = nil
        if n > 1 { group = craft.nextSymmetry; craft.nextSymmetry += 1 }
        q.symmetryGroup = group
        let id = craft.add(q)
        if n > 1 {
            for k in 1..<n {
                let a = Craft.rotated(attach, by: Double(k) * 2 * Double.pi / Double(n))
                _ = craft.cloneSubtree(id, parent: parent, attach: a, symmetryGroup: group)
            }
        }
        selected = id
        refresh()
        weldAt(id)
        if let g = group { for c in craft.parts where c.symmetryGroup == g && c.id != id { weldAt(c.id) } }
        return id
    }

    // MARK: drag & snap

    /// Start carrying a new part from the tray.
    func beginTrayDrag(_ kind: CraftPartKind, engine: EngineModel = .raptor3, rcsStyle: RCSStyle? = nil) {
        var c = Craft()
        var p = Craft.template(kind, engine: engine)
        if kind == .rcs { p.rcsStyle = rcsStyle }
        if let s = selected.flatMap({ craft.part($0) }) ?? craft.root, kind.resizableDiameter && !kind.flushMount && kind != .payload && kind != .rcsTank {
            p.diameter = s.kind == .engine || s.kind == .rcs ? p.diameter : s.diameter
        }
        if kind == .engine, let t = engineTarget().flatMap({ craft.part($0) }) {
            p.engine = engine.switched(to: t.propellant)
            p.propellant = t.propellant
        }
        let id = c.add(p)
        carried = c
        drag = Drag(ids: [id], isNew: true, original: craft)
    }

    /// Start moving an existing part (one-finger drag that began on it). The root is not moved (orbit instead).
    func beginMove(_ id: Int) -> Bool {
        guard let p = craft.part(id), p.parent != nil else { return false }
        drag = Drag(ids: craft.subtree(id), isNew: false, original: craft)
        selected = id
        return true
    }

    /// Finger moved: float the part under it and look for a snap target.
    /// `ray` from the camera through the finger; `camFwd` horizontal camera forward; `camDist` orbit distance.
    /// `finger` (view points) + `project` (world → view points) let snapping work in screen space too, so nodes
    /// snap from any camera angle (from below, side-on), not only when the part floats near them in 3-D.
    func updateDrag(ray: Ray, camDist: Double, overTray: Bool, finger: SIMD2<Double>? = nil,
                    project: ((DVec3) -> SIMD2<Double>?)? = nil) {
        guard var dr = drag else { return }
        dr.overTray = overTray
        let src = dr.isNew ? (carried ?? craft) : craft
        guard let head = dr.ids.first, let hp = src.part(head) else { return }
        // float on the vertical plane through the craft axis that faces the camera
        let o = origin
        var n = DVec3(ray.direction.x, 0, ray.direction.z)
        let nl = simd_length(n)
        n = nl > 1e-6 ? n / nl : DVec3(0, 0, 1)
        let denom = simd_dot(ray.direction, n)
        var hit: DVec3 = ray.origin + ray.direction * min(camDist, 60)
        if abs(denom) > 1e-5 {
            let t = simd_dot(o - ray.origin, n) / denom
            if t > 0.5 { hit = ray.origin + ray.direction * t }
        }
        let mid: Double = (hp.bottomY + hp.topY) / 2
        let rollQ = simd_quatd(angle: hp.roll, axis: DVec3(0, 1, 0))
        dr.freePose = CraftPose(position: hit - o - DVec3(0, mid, 0), rotation: rollQ)
        dr.target = overTray ? nil : findTarget(dr, ray: ray, camDist: camDist, part: hp, finger: finger, project: project)
        drag = dr
        revision += 1
    }

    /// Snap search: stack nodes first (bottom node onto an open top node and vice versa), then engine mount planes,
    /// then radial surface attach where the finger ray hits a part. Grid mode quantises angles (15°) and heights
    /// (0.25 m); free mode keeps the exact point and, with nothing hit, attaches to the nearest part where it floats.
    private func findTarget(_ dr: Drag, ray: Ray, camDist: Double, part hp: CraftPart,
                            finger: SIMD2<Double>?, project: ((DVec3) -> SIMD2<Double>?)?) -> (parent: Int, attach: CraftAttach)? {
        let excluded: Set<Int> = dr.isNew ? [] : Set(dr.ids)
        if craft.parts.isEmpty || (craft.parts.count == excluded.count) { return nil }
        let free = dr.freePose
        let snapR: Double = max(1.2, 0.07 * camDist)
        let o = origin
        /// Normalised snap distance (< 1 = snaps): the 3-D gap between the two nodes, their on-screen gap (40 pt) or
        /// the finger's distance to the target node on screen (34 pt), whichever is closest.
        func nodeScore(_ mine: DVec3, _ target: DVec3) -> Double {
            var best: Double = simd_length(mine - target) / snapR
            if let pr = project, let tp = pr(o + target) {
                if let mp = pr(o + mine) { best = min(best, simd_length(mp - tp) / 40) }
                if let f = finger { best = min(best, simd_length(f - tp) / 34) }
            }
            return best
        }
        // 1. stack nodes (grid mode and free mode alike: nodes are what makes a rocket)
        if hp.kind != .rcs && hp.kind != .engine {
            var best: (Int, CraftAttach, Double)? = nil
            for node in craft.openNodes(poses, excluding: excluded) {
                let parentPart = craft.part(node.part)
                if parentPart?.kind == .engine { continue }
                if node.top, let by = hp.bottomNode {
                    let d = nodeScore(free.point(DVec3(0, by, 0)), node.position)
                    if d < 1 && (best == nil || d < best!.2) { best = (node.part, .stackTop, d) }
                } else if !node.top, let ty = hp.topNode, hp.kind != .engine {
                    let d = nodeScore(free.point(DVec3(0, ty, 0)), node.position)
                    if d < 1 && (best == nil || d < best!.2) { best = (node.part, .stackBottom, d) }
                }
            }
            if let b = best { return (b.0, b.1) }
        }
        // 2. engines: a tank's / separator's thrust plane (the finger near or under its base disk)
        if hp.kind == .engine {
            // 2a. the finger ray through the thrust plane (works from below and from low angles: you point at the
            //     spot under the tank where the engine goes), or the finger on the plane's centre on screen
            var bestM: (Int, Double, Double, Double)? = nil         // part, radius, theta, score
            for p in craft.parts where !excluded.contains(p.id) {
                guard let my = p.mountY, let pose = poses[p.id] else { continue }
                let centre: DVec3 = pose.point(DVec3(0, my, 0))
                let maxR: Double = max(p.radius - hp.outerRadius - 0.05, 0)
                if abs(ray.direction.y) > 0.12 {
                    let t: Double = (o.y + centre.y - ray.origin.y) / ray.direction.y
                    if t > 0.3 {
                        let w: DVec3 = ray.origin + ray.direction * t
                        let local: DVec3 = pose.inverse.point(w - o)
                        let rr: Double = simd_length(SIMD2<Double>(local.x, local.z))
                        if rr < p.radius + 0.6 {
                            var r = rr
                            var th = atan2(local.z, local.x)
                            if gridSnap {
                                r = r < 0.6 ? 0 : (r / 0.1).rounded() * 0.1
                                th = (th / (Double.pi / 12)).rounded() * (Double.pi / 12)
                            }
                            r = min(r, maxR)
                            let sc: Double = rr / (p.radius + 0.6)
                            if bestM == nil || sc < bestM!.3 { bestM = (p.id, r, r < 0.01 ? 0 : th, sc) }
                        }
                    }
                }
                if let pr = project, let f = finger, let cp = pr(o + centre) {
                    let sc: Double = simd_length(f - cp) / 48
                    if sc < 1 && (bestM == nil || sc < bestM!.3) { bestM = (p.id, 0, 0, sc) }
                }
            }
            if let b = bestM { return (b.0, .mount(radius: b.1, theta: b.2)) }
            for p in craft.parts where !excluded.contains(p.id) {
                guard let my = p.mountY, let pose = poses[p.id] else { continue }
                let local: DVec3 = pose.inverse.point(free.position)
                let dy: Double = abs(local.y - my)
                let rr: Double = simd_length(SIMD2<Double>(local.x, local.z))
                if dy < max(2.5, snapR) && rr < p.radius + 0.3 {
                    var r = rr
                    var th = atan2(local.z, local.x)
                    let maxR: Double = max(p.radius - hp.outerRadius - 0.05, 0)
                    if gridSnap {
                        r = r < 0.6 ? 0 : (r / 0.1).rounded() * 0.1
                        th = (th / (Double.pi / 12)).rounded() * (Double.pi / 12)
                    }
                    r = min(r, maxR)
                    return (p.id, .mount(radius: r, theta: r < 0.01 ? 0 : th))
                }
            }
        }
        // 3. radial surface attach where the ray hits a part's side
        if let h = pick(ray, excluding: excluded), let p = craft.part(h.id), p.kind != .engine, let pose = poses[h.id] {
            let local: DVec3 = pose.inverse.point(h.point - origin)
            var th = atan2(local.z, local.x)
            var y = local.y
            if gridSnap {
                th = (th / (Double.pi / 12)).rounded() * (Double.pi / 12)
                y = (y / 0.25).rounded() * 0.25
            }
            y = min(max(y, p.bottomY), p.topY)
            return (h.id, .surface(theta: th, y: y))
        }
        // 4. free mode: anywhere, attached to the nearest part
        if !gridSnap {
            var best: (Int, Double)? = nil
            for p in craft.parts where !excluded.contains(p.id) {
                guard let pose = poses[p.id] else { continue }
                let d = simd_length(pose.position - free.position)
                if best == nil || d < best!.1 { best = (p.id, d) }
            }
            if let b = best, let pp = poses[b.0] {
                let local = pp.inverse.then(free)
                return (b.0, .free(position: local.position, rotation: CraftPose.vec(local.rotation)))
            }
        }
        return nil
    }

    /// Craft-frame pose the dragged head part would take at its target.
    func targetPose(_ dr: Drag) -> CraftPose? {
        guard let t = dr.target, let pp = poses[t.parent] else { return nil }
        let src = dr.isNew ? (carried ?? craft) : craft
        guard let head = dr.ids.first, var hp = src.part(head) else { return nil }
        hp.parent = t.parent
        hp.attach = t.attach
        var tmp = craft
        if let i = tmp.index(head), !dr.isNew { tmp.parts[i] = hp } else { tmp.parts.append(hp) }
        return pp.then(tmp.localPose(hp))
    }

    /// Finger lifted: attach at the target (with symmetry), delete over the tray, or put it back.
    func endDrag() {
        guard let dr = drag else { return }
        drag = nil
        defer { carried = nil }
        if dr.overTray {
            if !dr.isNew, let head = dr.ids.first {
                pushUndo()
                craft.remove(head)
                selected = nil
                commit("Part removed")
            }
            return
        }
        guard let t = dr.target else {
            if dr.isNew && craft.parts.isEmpty, let c = carried, let p = c.parts.first {
                pushUndo()
                let id = craft.add(p)
                selected = id
                weldAt(id)
                commit("\(p.kind.name) placed")
            } else if dr.isNew {
                say("Drop it near a node or on a part to attach")
            }
            return
        }
        pushUndo()
        let n: Int = {
            switch t.attach {
            case .surface, .free: return symmetry
            case .mount(let r, _): return r < 0.01 ? 1 : symmetry
            default: return 1
            }
        }()
        if dr.isNew, let c = carried, let p = c.parts.first {
            attachNew(p, parent: t.parent, attach: t.attach, symmetryN: n)
            commit("\(p.kind.name) attached")
        } else if let head = dr.ids.first {
            // moving an existing part: drop its old symmetry siblings' link, re-parent it
            if let i = craft.index(head) { craft.parts[i].symmetryGroup = nil }
            if craft.reattach(head, to: t.parent, attach: t.attach) {
                if n > 1 {
                    let g = craft.nextSymmetry
                    craft.nextSymmetry += 1
                    if let i = craft.index(head) { craft.parts[i].symmetryGroup = g }
                    for k in 1..<n {
                        let a = Craft.rotated(t.attach, by: Double(k) * 2 * Double.pi / Double(n))
                        _ = craft.cloneSubtree(head, parent: t.parent, attach: a, symmetryGroup: g)
                    }
                }
                refresh()
                weldAt(head)
                commit("Attached")
            } else {
                craft = dr.original
                undoStack.removeLast()
                commit("Can't attach a part to itself")
            }
        }
    }

    func cancelDrag() {
        if let dr = drag, !dr.isNew { craft = dr.original; refresh() }
        drag = nil
        carried = nil
    }

    var isDragging: Bool { drag != nil }

    /// Where the dragged part can go (world points; shown as rings while dragging so bottom nodes are visible):
    /// open stack nodes for stack parts, thrust-plane centres for engines. `on` = the current snap target.
    func nodeMarkers() -> [(id: String, world: DVec3, on: Bool)] {
        guard let dr = drag, !dr.overTray else { return [] }
        let src = dr.isNew ? (carried ?? craft) : craft
        guard let head = dr.ids.first, let hp = src.part(head) else { return [] }
        let excluded: Set<Int> = dr.isNew ? [] : Set(dr.ids)
        let o = origin
        var out: [(String, DVec3, Bool)] = []
        if hp.kind == .engine {
            for p in craft.parts where !excluded.contains(p.id) {
                guard let my = p.mountY, let pose = poses[p.id] else { continue }
                out.append(("m\(p.id)", o + pose.point(DVec3(0, my, 0)), dr.target?.parent == p.id))
            }
        } else if hp.kind != .rcs {
            for n in craft.openNodes(poses, excluding: excluded) {
                if craft.part(n.part)?.kind == .engine { continue }
                if n.top ? hp.bottomNode == nil : (hp.topNode == nil) { continue }
                let on: Bool = {
                    guard let t = dr.target, t.parent == n.part else { return false }
                    if case .stackTop = t.attach { return n.top }
                    if case .stackBottom = t.attach { return !n.top }
                    return false
                }()
                out.append(("\(n.top ? "t" : "b")\(n.part)", o + n.position, on))
            }
        }
        return out
    }

    func setOverTray(_ over: Bool) {
        guard var d = drag else { return }
        d.overTray = over
        if over { d.target = nil }
        drag = d
    }

    // MARK: weld flash

    func weldAt(_ id: Int) {
        guard let p = craft.part(id), let w = worldPose(id) else { return }
        attachCount += 1
        bounce[id] = 0
        let seamY: Double
        switch p.attach {
        case .stackTop: seamY = p.bottomNode ?? p.bottomY
        case .stackBottom: seamY = p.topNode ?? p.topY
        case .mount: seamY = 0
        default: seamY = (p.bottomY + p.topY) / 2
        }
        let r: Double = p.kind == .engine ? 0.35 : (p.kind == .rcs ? p.rcsKind.outerRadius + 0.05 : p.outerRadius)
        welds.append(WeldFX(center: w.point(DVec3(0, seamY, 0)), axis: w.vector(DVec3(0, 1, 0)), radius: r))
    }
}
