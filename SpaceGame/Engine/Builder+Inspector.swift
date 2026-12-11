// Builder+Inspector.swift — inspector edits on the selected part (symmetry siblings follow): propellant, engine,
// height / diameter, skirts, gimbal limit, finish, activation stage, payload mass, roll, delete, duplicate; and
// action groups (add / rename / remove / move, assign / unassign the selection).
// Depends on: Craft / CraftPart (Physics/), undo via pushUndo / commit (Builder.swift).
// Moved verbatim from Builder.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension Builder {

    // MARK: inspector edits (selected part; symmetry siblings follow)

    func setPropellant(_ prop: Propellant) {
        guard let s = selected else { return }
        pushUndo()
        craft.setPropellant(prop, forStageOf: s)
        commit("\(prop.name): tanks and engines in this stage switched")
    }

    func setEngine(_ e: EngineModel) {
        guard let s = selected, craft.part(s)?.kind == .engine else { return }
        pushUndo()
        craft.edit(s) { $0.engine = e; $0.propellant = e.propellant }
        // the fuel rule: the tanks feeding it follow the engine's propellant
        craft.setPropellant(e.propellant, forStageOf: s)
        craft.edit(s) { $0.engine = e }
        commit("\(e.name) · tanks set to \(e.propellant.name)")
    }

    func setHeight(_ h: Double, live: Bool = false) {
        guard let s = selected else { return }
        if !live { pushUndo() }
        let q: Double = gridSnap ? (h / 0.25).rounded() * 0.25 : (h / 0.05).rounded() * 0.05
        craft.resize(s, height: q)
        if live { refresh() } else { commit() }
    }

    func setDiameter(_ d: Double, live: Bool = false) {
        guard let s = selected else { return }
        if !live { pushUndo() }
        let q: Double = gridSnap ? (d / 0.1).rounded() * 0.1 : (d / 0.02).rounded() * 0.02
        craft.resize(s, diameter: q)
        if live { refresh() } else { commit() }
    }

    /// Start of a handle drag / slider scrub (one undo step for the whole gesture).
    func beginLiveEdit() { pushUndo() }
    func endLiveEdit() { commit() }

    func setSkirts(aft: Double? = nil, forward: Double? = nil) {
        guard let s = selected else { return }
        pushUndo()
        craft.edit(s) { p in
            if let a = aft { p.aftSkirt = max(0, min(a, 8)) }
            if let f = forward { p.forwardSkirt = max(0, min(f, 8)) }
        }
        commit()
    }

    /// Engines: gimbal range limit (deg; the engine's full range = no limit). Symmetry siblings follow.
    func setGimbalLimit(_ deg: Double, live: Bool = false) {
        guard let s = selected, let p = craft.part(s), let e = p.engine else { return }
        let full: Double = e.def.maxGimbalDeg
        let v: Double = (min(max(deg, 0), full) * 2).rounded() / 2
        for id in siblings(s) { craft.edit(id) { $0.gimbalLimit = v >= full - 0.01 ? nil : v } }
        if live { refresh(); CraftStore.saveCurrent(craft, source: sourceKey) } else { pushUndo(); commit() }
    }

    /// Tanks: mark as a landing header tank (propulsion round). Symmetry siblings follow.
    func setHeaderTank(_ on: Bool) {
        guard let s = selected, craft.part(s)?.kind == .tank else { return }
        pushUndo()
        for id in siblings(s) { craft.edit(id) { $0.headerTank = on ? true : nil } }
        commit()
    }

    /// RCS tanks: inside the parent tank (hidden) or on its skin. Symmetry siblings follow.
    func setInside(_ on: Bool) {
        guard let s = selected, let p = craft.part(s), p.kind == .rcsTank else { return }
        guard !on || craft.part(p.parent ?? -1)?.kind == .tank else { say("Put the RCS tank on a tank first"); return }
        pushUndo()
        for id in siblings(s) { craft.edit(id) { $0.inside = on ? true : nil } }
        commit(on ? "RCS tank inside the tank" : "RCS tank on the skin")
    }

    /// RCS thrusters: the kind (quad block, flush ports, single nozzle, biprop pod). Symmetry siblings follow.
    func setRCSStyle(_ st: RCSStyle) {
        guard let s = selected, craft.part(s)?.kind == .rcs else { return }
        pushUndo()
        for id in siblings(s) { craft.edit(id) { $0.rcsStyle = st == .quad ? nil : st } }
        commit(st.name)
    }

    /// PART STYLE: skin finish (nil = automatic). Symmetry siblings follow.
    func setFinish(_ f: PartFinish?) {
        guard let s = selected else { return }
        pushUndo()
        for id in siblings(s) { craft.edit(id) { $0.finish = f } }
        commit()
    }

    /// Engine type stepper (< Raptor 3 >): the next / previous model; the fuel rule switches the stage's tanks.
    func stepEngine(_ dir: Int) {
        guard let s = selected, let e = craft.part(s)?.engine else { return }
        let all = EngineModel.allCases
        let i = all.firstIndex(of: e) ?? 0
        let n = all.count
        setEngine(all[((i + dir) % n + n) % n])
    }

    /// Activation group stepper (< None >): the selection leaves every action, then joins `id` (nil = none).
    func setActivation(_ id: Int?) {
        let ids = selection
        guard !ids.isEmpty else { return }
        pushUndo()
        for a in craft.actions { for pid in ids { craft.unassign(pid, fromAction: a.id) } }
        if let aid = id, craft.actions.contains(where: { $0.id == aid }) {
            for pid in ids where craft.part(pid).map({ Craft.actionable($0.kind) }) ?? false { craft.assign(pid, toAction: aid) }
        }
        commit(id == nil ? "No action group" : "Added to \(craft.actions.first { $0.id == id }?.name ?? "action")")
    }

    /// The part and its symmetry siblings.
    private func siblings(_ id: Int) -> [Int] {
        guard let g = craft.part(id)?.symmetryGroup else { return [id] }
        return craft.parts.filter { $0.symmetryGroup == g }.map { $0.id }
    }

    func setPayloadMass(_ m: Double) {
        guard let s = selected else { return }
        craft.edit(s) { $0.payloadMass = max(100, min(m, 150_000)) }
        refresh()
        CraftStore.saveCurrent(craft, source: sourceKey)
    }

    func roll(by a: Double) {
        guard let s = selected else { return }
        pushUndo()
        let step: Double = gridSnap ? (a / (Double.pi / 12)).rounded() * (Double.pi / 12) : a
        craft.edit(s) { p in
            switch p.attach {
            case .surface(let th, let y): p.attach = .surface(theta: th + step, y: y)
            case .mount(let r, let th): p.attach = .mount(radius: r, theta: th + step)
            default: p.roll += step
            }
        }
        commit()
    }

    func deleteSelected() {
        guard let s = selected else { return }
        pushUndo()
        craft.remove(s)
        selected = nil
        multi = []
        commit("Deleted")
    }

    func duplicateSelected() {
        guard let s = selected, let p = craft.part(s) else { return }
        pushUndo()
        switch p.attach {
        case .surface, .mount, .free:
            guard let par = p.parent else { break }
            let a = Craft.rotated(p.attach, by: Double.pi / 2)
            if let nid = craft.cloneSubtree(s, parent: par, attach: a, symmetryGroup: nil) { selected = nid; refresh(); weldAt(nid) }
        default:
            // stack parts: a copy on the topmost free top node
            guard let node = freeTopNode() else { say("No free node for a copy"); undoStack.removeLast(); return }
            if let nid = craft.cloneSubtree(s, parent: node, attach: .stackTop, symmetryGroup: nil) { selected = nid; refresh(); weldAt(nid) }
        }
        commit("Duplicated")
    }

    // MARK: action groups (optional: only what the player assigns from the inspector)

    func addAction() -> Int {
        pushUndo()
        let id = craft.addAction()
        commit()
        return id
    }
    func renameAction(_ id: Int, _ name: String) {
        guard let i = craft.actions.firstIndex(where: { $0.id == id }) else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        craft.actions[i].name = n.isEmpty ? "Action \(i + 1)" : String(n.prefix(24))
        commit()
    }
    func removeAction(_ id: Int) {
        pushUndo()
        craft.actions.removeAll { $0.id == id }
        commit()
    }
    func moveAction(_ id: Int, by d: Int) {
        guard let i = craft.actions.firstIndex(where: { $0.id == id }) else { return }
        let j = i + d
        guard j >= 0 && j < craft.actions.count else { return }
        pushUndo()
        craft.actions.swapAt(i, j)
        commit()
    }
    /// Actionable parts of the selection (the inspector's part + multi-selected ones).
    private var actionableSelection: [Int] {
        selection.filter { craft.part($0).map { Craft.actionable($0.kind) } ?? false }
    }
    /// Inspector → "Add to action": every selected part (with its symmetry siblings) joins action `id`
    /// (grouping: two engines in "Engine 1" fire together).
    func assignSelected(toAction id: Int) {
        let ids = actionableSelection
        guard !ids.isEmpty, craft.actions.contains(where: { $0.id == id }) else { return }
        pushUndo()
        for pid in ids { craft.assign(pid, toAction: id) }
        commit("Added to \(craft.actions.first { $0.id == id }?.name ?? "action")")
    }
    /// "New action" row: an existing name joins that group (no duplicates), otherwise a new action with the name.
    func assignSelected(toActionNamed name: String) {
        let ids = actionableSelection
        guard !ids.isEmpty else { return }
        pushUndo()
        let trimmed = String(name.trimmingCharacters(in: .whitespaces).prefix(24))
        let aid: Int = craft.action(named: trimmed)?.id ?? craft.addAction(trimmed.isEmpty ? nil : trimmed)
        for pid in ids { craft.assign(pid, toAction: aid) }
        commit("Added to \(craft.actions.first { $0.id == aid }?.name ?? "action")")
    }
    func unassignSelected(fromAction id: Int) {
        let ids = selection
        guard !ids.isEmpty else { return }
        pushUndo()
        for pid in ids { craft.unassign(pid, fromAction: id) }
        commit("Removed from action")
    }
    func unassign(_ part: Int, fromAction id: Int) {
        pushUndo()
        craft.unassign(part, fromAction: id)
        commit()
    }
}
