// Builder+UIState.swift — what the UI reads: resize-handle world points (projected by the engine) and uiState(),
// the BuilderUIState snapshot (selection, stats, stages, actions, save state, toast).
// Depends on: BuilderState.swift types, CraftStats.
// Moved verbatim from Builder.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension Builder {

    // MARK: handles (screen points via a projector supplied by the engine)

    /// Height handle at the top of the selected resizable part, diameter handle on its side (facing the camera).
    func handleWorldPoints(camRight: DVec3) -> [(String, DVec3)] {
        guard drag == nil, let s = selected, let p = craft.part(s), let w = worldPose(s) else { return [] }
        var out: [(String, DVec3)] = []
        if p.kind.resizableHeight { out.append(("height", w.point(DVec3(0, p.topY, 0)))) }
        if p.kind.resizableDiameter {
            let mid: Double = (p.bottomY + p.topY) / 2
            out.append(("diameter", w.point(DVec3(0, mid, 0)) + camRight * p.radius))
        }
        return out
    }

    // MARK: UI

    func uiState() -> BuilderUIState {
        var u = BuilderUIState()
        u.symmetryCount = symmetry
        u.gridSnap = gridSnap
        u.partCount = craft.parts.count
        u.totalMassT = stats.totalMass / 1000
        u.heightM = stats.height
        u.deltaV = stats.totalDeltaV
        u.liftoffTWR = stats.liftoffTWR
        u.craftName = craft.name
        u.unsaved = unsaved
        u.hasSaveFile = hasSaveFile
        u.canUndo = !undoStack.isEmpty
        u.canRedo = !redoStack.isEmpty
        u.dragging = drag != nil
        u.dragSnapped = drag?.target != nil
        u.toast = toast
        u.attachCount = attachCount
        u.launchProblem = CraftFlightPlan.problem(craft)
        u.preflight = CraftFlightPlan.preflight(craft)
        u.catchPlan = craft.towerCatchPlan()
        u.heatShield = craft.heatShield
        u.cutaway = cutaway
        u.deployPreview = deployPreview
        for st in stats.stages {
            let eName: String = st.engines.first.flatMap { craft.part($0)?.engine?.name } ?? "—"
            u.stages.append(BuilderStageRow(id: st.index, engines: st.engines.count, engineName: eName,
                                            propellant: st.propellantType?.name ?? "—", massT: st.massAtIgnition / 1000,
                                            deltaV: st.deltaV, twr: st.twr, burn: st.burnTime))
        }
        for a in craft.actions {
            var seenGroups = Set<Int>()
            var rows: [BuilderActionPart] = []
            for pid in a.parts {
                guard let p = craft.part(pid) else { continue }
                if let g = p.symmetryGroup { if seenGroups.contains(g) { continue }; seenGroups.insert(g) }
                let n = craft.parts.filter { p.symmetryGroup != nil && $0.symmetryGroup == p.symmetryGroup }.count
                let base: String = p.displayName
                rows.append(BuilderActionPart(id: pid, name: n > 1 ? "\(base) ×\(n)" : base))
            }
            u.actions.append(BuilderActionRow(id: a.id, name: a.name, parts: rows, count: a.parts.count))
        }
        if let s = selected, let p = craft.part(s) {
            u.selected = p
            u.selectedActionable = Craft.actionable(p.kind)
            let sel = Set(selection)
            u.selectedActions = craft.actions.filter { a in a.parts.contains { sel.contains($0) } }.map { $0.id }
            u.selectedName = p.displayName
            u.selectionCount = selection.count
            u.multiSelect = multiSelect
            u.selectedMass = p.wetMass
            u.selectedProp = p.propellantMass
            if let e = p.engine {
                let sl = e.performance(ambient: Atmosphere.p0), v = e.performance(ambient: 0)
                u.selectedThrustSL = sl.thrust; u.selectedThrustVac = v.thrust
                u.selectedIspSL = sl.isp; u.selectedIspVac = v.isp
            }
            u.selectedStage = (stats.stages.firstIndex { $0.parts.contains(s) } ?? 0) + 1
        }
        return u
    }
}
