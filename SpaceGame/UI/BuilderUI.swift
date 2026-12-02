import SwiftUI
import UIKit

// BUILDER screen (Mega Bay): top bar (Menu · Undo · Redo · Snap/Free · Symmetry · Actions · Stages … LAUNCH),
// collapsible part tray on the left (tabs, part tiles: tap = auto-attach, drag sideways out = carry and snap),
// inspector card on the right for the tapped part, stat pills bottom-centre, movable Staging / Actions panels,
// toasts, pre-launch check card. All looks come from Theme.swift. Laid out inside the safe area.

private enum TrayTab: Int, CaseIterable {
    case parts, engines, fuel
    var title: String { ["PARTS", "ENGINES", "FUEL"][rawValue] }
}

/// One tray entry.
private struct TrayItem: Identifiable {
    let id: String
    let kind: CraftPartKind
    var engine: EngineModel = .raptor3
    var propellant: Propellant = .methalox
    let name: String
}

struct BuilderUI: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let size: CGSize                       // safe-area container
    @Environment(\.uiScale) private var s
    @State private var tab: TrayTab = .parts
    @State private var trayOpen = true
    @State private var inspectorOpen = true
    @State private var showStages = false
    @State private var showActions = false
    @State private var carrying: String? = nil
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var renameActionID: Int? = nil
    @State private var actionDraft = ""
    @State private var preflightShown = false
    @State private var actionSheet = false
    @State private var newActionName = ""

    private var b: BuilderUIState { ui.builder }
    /// Small screens: the tray and inspector collapse to icons when both would crowd the rocket.
    private var tight: Bool { size.width < 720 }

    var body: some View {
        ZStack {
            topBar
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            tray
                .padding(.top, 58 * s)
                .padding(.bottom, 46 * s)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if b.selected != nil {
                inspector
                    .padding(.top, 58 * s)
                    .padding(.bottom, 46 * s)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            statPills
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            if showStages {
                DraggablePanel(id: "builder.stages", alignment: .bottomLeading, bounds: size) { stagesCard }
            }
            if showActions {
                DraggablePanel(id: "builder.actions", alignment: .bottomTrailing, bounds: size) { actionsCard }
            }
            if let t = b.toast {
                Toast(text: t)
                    .padding(.top, 54 * s)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
            }
            if preflightShown { preflightCard }
            if actionSheet && b.selected != nil { actionSheetCard }
        }
        .animation(Theme.spring, value: b.selected?.id)
        .animation(Theme.spring, value: b.toast)
        .animation(Theme.spring, value: trayOpen)
        .onChange(of: b.attachCount) { _, _ in Haptics.snap() }
        .onAppear { if tight { inspectorOpen = false } }
        .alert("Name your rocket", isPresented: $renaming) {
            TextField("Name", text: $nameDraft)
            Button("Save") { engine.builderEdit { $0.rename(nameDraft); $0.save() } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename action", isPresented: Binding(get: { renameActionID != nil }, set: { if !$0 { renameActionID = nil } })) {
            TextField("Name", text: $actionDraft)
            Button("Save") { if let id = renameActionID { engine.builderEdit { $0.renameAction(id, actionDraft) } }; renameActionID = nil }
            Button("Cancel", role: .cancel) { renameActionID = nil }
        }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 4 * s) {
            IconButton(symbol: "line.3.horizontal", label: "Menu") { engine.showMenu() }
            IconButton(symbol: "arrow.uturn.backward", label: "Undo", enabled: b.canUndo) { engine.builderEdit { $0.undo() } }
            IconButton(symbol: "arrow.uturn.forward", label: "Redo", enabled: b.canRedo) { engine.builderEdit { $0.redo() } }
            IconButton(symbol: b.gridSnap ? "square.grid.3x3.fill" : "hand.draw", label: b.gridSnap ? "Snap" : "Free", active: b.gridSnap) {
                engine.builderEdit { $0.gridSnap.toggle() }
            }
            IconButton(symbol: "rotate.3d", label: "Sym ×\(b.symmetryCount)", active: b.symmetryCount > 1) {
                let steps = [1, 2, 3, 4, 6, 8]
                let i = steps.firstIndex(of: b.symmetryCount) ?? 0
                engine.builderEdit { $0.symmetry = steps[(i + 1) % steps.count] }
            }
            if !tight || !trayOpen {
                IconButton(symbol: "bolt.circle", label: "Actions", active: showActions, toggles: true) { showActions.toggle() }
                IconButton(symbol: "square.stack.3d.up", label: "Stages", active: showStages, toggles: true) { showStages.toggle() }
            }
            Spacer(minLength: 4)
            Button {
                Haptics.tap()
                nameDraft = b.craftName
                renaming = true
            } label: {
                SceneText(text: b.craftName, size: 12)
                    .frame(maxWidth: 140 * s)
                    .frame(minHeight: Theme.minTap)
            }
            GlowButton(title: "LAUNCH", symbol: "flame.fill", enabled: b.launchProblem == nil) {
                if b.preflight?.ok == true { engine.builderLaunch() } else { preflightShown = true }
            }
        }
    }

    // MARK: tray

    private var items: [TrayItem] {
        switch tab {
        case .parts:
            return [TrayItem(id: "tank", kind: .tank, name: "Tank"),
                    TrayItem(id: "nose", kind: .noseCone, name: "Nose"),
                    TrayItem(id: "fairing", kind: .fairing, name: "Fairing"),
                    TrayItem(id: "payload", kind: .payload, name: "Payload"),
                    TrayItem(id: "decoupler", kind: .decoupler, name: "Decoupler"),
                    TrayItem(id: "interstage", kind: .interstage, name: "Interstage"),
                    TrayItem(id: "rcs", kind: .rcs, name: "RCS")]
        case .engines:
            return EngineModel.allCases.map { TrayItem(id: $0.rawValue, kind: .engine, engine: $0, propellant: $0.propellant, name: $0.name) }
        case .fuel:
            return Propellant.allCases.map { TrayItem(id: "tank." + $0.rawValue, kind: .tank, propellant: $0, name: $0.name) }
        }
    }

    private var tray: some View {
        Card(padding: 6) {
            VStack(spacing: 6 * s) {
                HStack(spacing: 2 * s) {
                    if trayOpen {
                        ForEach(TrayTab.allCases, id: \.rawValue) { t in
                            Button {
                                Haptics.tap()
                                tab = t
                            } label: {
                                Text(t.title).font(Theme.label(8.5 * s)).foregroundColor(tab == t ? Theme.ink : Theme.inkSoft)
                                    .padding(.horizontal, 6 * s).frame(height: 22 * s)
                                    .background(Capsule().fill(tab == t ? Theme.cardStrong : Color.clear))
                                    .frame(minHeight: 32)
                                    .contentShape(Rectangle())
                            }
                        }
                    }
                    Button {
                        Haptics.tap()
                        trayOpen.toggle()
                    } label: {
                        Image(systemName: trayOpen ? "chevron.left" : "square.grid.2x2.fill")
                            .font(Theme.icon(13 * s)).foregroundColor(Theme.accent)
                            .frame(width: 30 * s, height: 30 * s)
                            .frame(minWidth: 36, minHeight: 36)
                            .contentShape(Rectangle())
                    }
                }
                if trayOpen {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(columns: [GridItem(.fixed(60 * s), spacing: 6 * s), GridItem(.fixed(60 * s), spacing: 6 * s)], spacing: 6 * s) {
                            ForEach(items) { it in tile(it) }
                        }
                        .padding(.bottom, 4)
                    }
                    Text("Tap to add · drag out to place · drop here to delete")
                        .font(Theme.body(7 * s)).foregroundColor(Theme.inkSoft).multilineTextAlignment(.center)
                        .frame(width: 126 * s)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(width: trayOpen ? 146 * s : nil)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { engine.builderTrayFrame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in engine.builderTrayFrame = f }
        })
    }

    private func tile(_ it: TrayItem) -> some View {
        VStack(spacing: 1) {
            PartGlyph(kind: it.kind, engine: it.kind == .engine ? it.engine : nil)
                .frame(width: 34 * s, height: 34 * s)
                .overlay(alignment: .bottomTrailing) {
                    if it.kind == .tank {
                        Circle().fill(Theme.fuel(it.propellant.name)).frame(width: 8 * s, height: 8 * s)
                    }
                }
            Text(it.name).font(Theme.label(7.5 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(width: 60 * s, height: 60 * s)
        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
            .fill(carrying == it.id ? Theme.accentWash : Theme.cardStrong)
            .shadow(color: Theme.shadow, radius: 3 * s, x: 0, y: 1.5 * s))
        .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
            .stroke(carrying == it.id ? Theme.accent : Color.clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.tap()
            add(it)
        }
        // drag sideways out of the tray = carry the part into the bay (vertical drags keep scrolling the tray)
        .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .global)
                .onChanged { v in
                    if carrying == nil {
                        guard abs(v.translation.width) > abs(v.translation.height) * 1.2 else { return }
                        carrying = it.id
                        Haptics.tap()
                    }
                    guard carrying == it.id else { return }
                    let over = engine.builderTrayFrame.contains(v.location)
                    engine.builderTrayDrag(it.kind, engine: it.engine, at: v.location, overTray: over)
                }
                .onEnded { v in
                    guard carrying == it.id else { return }
                    carrying = nil
                    engine.builderTrayDragEnd(overTray: engine.builderTrayFrame.contains(v.location))
                    if it.kind == .tank && it.propellant != .methalox, let sel = engine.builder.selected,
                       engine.builder.craft.part(sel)?.kind == .tank {
                        engine.builderEdit { $0.setPropellant(it.propellant) }
                    }
                }
        )
    }

    private func add(_ it: TrayItem) {
        engine.builderQuickAdd(it.kind, engine: it.engine)
        if it.kind == .tank && it.propellant != .methalox {
            engine.builderEdit { $0.setPropellant(it.propellant) }
        }
    }

    // MARK: inspector

    private var inspector: some View {
        Card(padding: 9) {
            if let p = b.selected {
                VStack(alignment: .leading, spacing: 7 * s) {
                    PartCardHeader(kind: p.kind, engine: p.engine, title: b.selectedName,
                                   subtitle: "Stage \(b.selectedStage) · \(GameSettings.mass(b.selectedMass))",
                                   open: $inspectorOpen) { engine.builderEdit { $0.select(nil) } }
                    if inspectorOpen {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 8 * s) { details(p) }
                        }
                    }
                }
                .frame(width: 186 * s)
            }
        }
    }

    @ViewBuilder private func details(_ p: CraftPart) -> some View {
        if p.kind == .tank || p.kind == .engine {
            Text("FUEL").font(Theme.label(7.5 * s)).foregroundColor(Theme.inkSoft)
            let props = Propellant.allCases
            SegmentedPills(options: props.map { $0.name }, selected: props.firstIndex(of: p.propellant) ?? 0,
                           tints: props.map { Theme.fuel($0.name) }) { i in
                engine.builderEdit { $0.setPropellant(props[i]) }
            }
            Text(p.kind == .engine ? "Every tank feeding this engine switches with it" : "Mixed tank: \(p.propellant.detail), common bulkhead, O/F \(String(format: "%.2f", p.propellant.mixtureRatio))")
                .font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
        }
        if p.kind == .engine, let e = p.engine {
            SegmentedPills(options: ["Sea level", "Vacuum"], selected: e.vacuumOptimised ? 1 : 0) { i in
                let want: EngineModel = i == 1 ? (e.vacuumOptimised ? e : vacuumOf(e)) : (e.vacuumOptimised ? seaLevelOf(e) : e)
                engine.builderEdit { $0.setEngine(want) }
            }
            StatRow(k: "Thrust SL", v: GameSettings.force(b.selectedThrustSL))
            StatRow(k: "Thrust vac", v: GameSettings.force(b.selectedThrustVac))
            StatRow(k: "Isp SL / vac", v: String(format: "%.0f / %.0f s", b.selectedIspSL, b.selectedIspVac))
            StatRow(k: "Exit Ø · length", v: String(format: "%.2f · %.1f m", e.def.exitDiameterM, e.def.heightM))
        }
        if p.kind.resizableHeight {
            sliderRow("Length", value: p.height, range: 0.5...80, unit: "m") { v, phase in engine.builderEdit { b in liveEdit(b, phase) { b.setHeight(v, live: true) } } }
        }
        if p.kind.resizableDiameter {
            sliderRow("Diameter", value: p.diameter, range: 0.6...15, unit: "m") { v, phase in engine.builderEdit { b in liveEdit(b, phase) { b.setDiameter(v, live: true) } } }
        }
        if p.kind == .tank {
            HStack(spacing: 6 * s) {
                stepper("Aft skirt", p.aftSkirt) { d in engine.builderEdit { $0.setSkirts(aft: p.aftSkirt + d) } }
                stepper("Fwd skirt", p.forwardSkirt) { d in engine.builderEdit { $0.setSkirts(forward: p.forwardSkirt + d) } }
            }
            StatRow(k: "Propellant", v: GameSettings.mass(b.selectedProp), tint: Theme.fuel(p.propellant.name))
            StatRow(k: "Dry mass", v: GameSettings.mass(p.dryMass))
        }
        if p.kind == .payload {
            sliderRow("Payload", value: p.payloadMass / 1000, range: 0.1...150, unit: "t") { v, _ in engine.builderEdit { $0.setPayloadMass(v * 1000) } }
        }
        // actions (optional assignment)
        if b.selectedActionable {
            SectionLabel(text: "Action groups")
            let names: [String] = b.actions.filter { b.selectedActions.contains($0.id) }.map { $0.name }
            if !names.isEmpty {
                Text("In " + names.joined(separator: ", ")).font(Theme.body(8 * s)).foregroundColor(Theme.good)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SoftButton(title: b.selectionCount > 1 ? "Add \(b.selectionCount) parts to action…" : "Add to action…", symbol: "bolt.circle",
                       filled: true) {
                newActionName = ""
                actionSheet = true
            }
            SoftButton(title: b.multiSelect ? "Done selecting (\(b.selectionCount))" : "Select more parts", symbol: "checklist",
                       tint: b.multiSelect ? Theme.good : Theme.accent, filled: b.multiSelect) {
                engine.builderEdit { $0.multiSelect.toggle() }
            }
            if b.multiSelect {
                Text("Tap more parts in the bay to add them (tap again to drop one).").font(Theme.body(7.5 * s))
                    .foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack(spacing: 6 * s) {
            SoftButton(title: "", symbol: "rotate.left") { engine.builderEdit { $0.roll(by: -Double.pi / 12) } }
            SoftButton(title: "", symbol: "rotate.right") { engine.builderEdit { $0.roll(by: Double.pi / 12) } }
            SoftButton(title: "Copy", symbol: "plus.square.on.square") { engine.builderEdit { $0.duplicateSelected() } }
        }
        SoftButton(title: "Delete part", symbol: "trash", tint: Theme.danger) { engine.builderEdit { $0.deleteSelected() } }
    }

    private func vacuumOf(_ e: EngineModel) -> EngineModel {
        switch e.propellant {
        case .methalox: return .raptor3Vac
        case .kerolox: return .merlinVac
        case .hydrolox: return .j2x
        }
    }
    private func seaLevelOf(_ e: EngineModel) -> EngineModel {
        switch e.propellant {
        case .methalox: return .raptor3
        case .kerolox: return .merlin1D
        case .hydrolox: return .rs25
        }
    }

    private func liveEdit(_ b: Builder, _ phase: Int, _ f: () -> Void) {
        if phase == 0 { b.beginLiveEdit() }
        f()
        if phase == 2 { b.endLiveEdit() }
    }

    /// Slider with the value; `set(value, phase)` phase 0 = began, 1 = moving, 2 = ended (one undo per scrub).
    private func sliderRow(_ title: String, value: Double, range: ClosedRange<Double>, unit: String,
                           set: @escaping (Double, Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(title).font(Theme.label(9 * s)).foregroundColor(Theme.ink)
                Spacer()
                Text(unit == "m" ? GameSettings.length(value) : String(format: "%.1f %@", value, unit))
                    .font(Theme.number(9.5 * s)).monospacedDigit().foregroundColor(Theme.accent)
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { v in
                       let span: Double = max(range.upperBound - range.lowerBound, 1e-9)
                       if Int(((value - range.lowerBound) / span * 10).rounded(.down)) != Int(((v - range.lowerBound) / span * 10).rounded(.down)) {
                           Haptics.detent((v - range.lowerBound) / span)
                       }
                       set(v, 1)
                   }),
                   in: range, onEditingChanged: { editing in set(value, editing ? 0 : 2) })
                .tint(Theme.accent)
        }
    }

    private func stepper(_ title: String, _ v: Double, _ change: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 1) {
            Text(title).font(Theme.label(7.5 * s)).foregroundColor(Theme.inkSoft)
            HStack(spacing: 2) {
                Button { Haptics.tap(); change(-0.5) } label: { Image(systemName: "minus").frame(width: 30, height: 30).contentShape(Rectangle()) }
                Text(String(format: "%.1f", v)).font(Theme.number(9 * s)).monospacedDigit().foregroundColor(Theme.ink).frame(minWidth: 24)
                Button { Haptics.tap(); change(0.5) } label: { Image(systemName: "plus").frame(width: 30, height: 30).contentShape(Rectangle()) }
            }
            .font(Theme.icon(10 * s)).foregroundColor(Theme.accent)
        }
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).fill(Theme.inkFaint.opacity(0.5)))
    }

    // MARK: stats

    private var statPills: some View {
        HStack(spacing: 6 * s) {
            StatPill(title: "Mass", value: GameSettings.mass(b.totalMassT * 1000))
            StatPill(title: "TWR", value: String(format: "%.2f", b.liftoffTWR), tint: b.liftoffTWR < 1.1 ? Theme.warn : Theme.ink)
            StatPill(title: "Delta-V", value: GameSettings.deltaV(b.deltaV),
                     tint: (b.preflight?.shortfall ?? 0) > 0 ? Theme.warn : Theme.ink)
            if !tight { StatPill(title: "Height", value: GameSettings.length(b.heightM)) }
            if let p = b.launchProblem {
                Text(p).font(Theme.label(8.5 * s)).foregroundColor(Theme.onAccent).lineLimit(2).minimumScaleFactor(0.7)
                    .padding(.horizontal, 10 * s).frame(maxWidth: 220 * s).frame(height: 36 * s)
                    .background(Capsule().fill(Theme.warn))
            }
        }
        .padding(.bottom, 2)
    }

    private var stagesCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 5 * s) {
                CardTitle(text: "Stages")
                ForEach(b.stages.reversed()) { st in
                    HStack(spacing: 6 * s) {
                        NumberBadge(number: st.id + 1, tint: Theme.fuel(st.propellant), size: 22)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(st.engines)× \(st.engineName)").font(Theme.label(8.5 * s)).foregroundColor(Theme.ink).lineLimit(1)
                            Text(String(format: "%@ · TWR %.2f · %.0f s", GameSettings.deltaV(st.deltaV), st.twr, st.burn))
                                .font(Theme.number(8 * s)).monospacedDigit().foregroundColor(Theme.inkSoft).lineLimit(1)
                        }
                    }
                }
            }
            .frame(width: 190 * s, alignment: .leading)
        }
    }

    private var actionsCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 5 * s) {
                HStack {
                    CardTitle(text: "Actions")
                    Spacer()
                    SmallIconButton(symbol: "plus.circle.fill", tint: Theme.accent) { engine.builderEdit { _ = $0.addAction() } }
                }
                if b.actions.isEmpty {
                    Text("Tap a part, then “Add to action” in its card.").font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6 * s) {
                        ForEach(Array(b.actions.enumerated()), id: \.element.id) { i, a in
                            VStack(alignment: .leading, spacing: 2 * s) {
                                HStack(spacing: 2) {
                                    NumberBadge(number: i + 1)
                                    Button {
                                        Haptics.tap()
                                        actionDraft = a.name
                                        renameActionID = a.id
                                    } label: {
                                        Text(a.name).font(Theme.title(9.5 * s)).foregroundColor(Theme.ink).lineLimit(1)
                                    }
                                    Text("\(a.count)").font(Theme.number(8 * s)).foregroundColor(Theme.inkSoft)
                                    Spacer(minLength: 2)
                                    smallIcon("chevron.up") { engine.builderEdit { $0.moveAction(a.id, by: -1) } }
                                    smallIcon("chevron.down") { engine.builderEdit { $0.moveAction(a.id, by: 1) } }
                                    smallIcon("trash") { engine.builderEdit { $0.removeAction(a.id) } }
                                }
                                ForEach(a.parts) { p in
                                    HStack {
                                        Text("· " + p.name).font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
                                        Spacer()
                                        smallIcon("minus.circle") { engine.builderEdit { $0.unassign(p.id, fromAction: a.id) } }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 160 * s)
            }
            .frame(width: 200 * s, alignment: .leading)
        }
    }

    private func smallIcon(_ name: String, _ action: @escaping () -> Void) -> some View {
        SmallIconButton(symbol: name, action: action)
    }

    // MARK: add-to-action sheet (Ren 02:37): existing actions first (tap = add the selection to that group, tap again
    // = remove it), then "New action" with name suggestions; typing an existing name joins that group.

    private var nameMatch: BuilderActionRow? {
        let key = newActionName.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        return b.actions.first { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == key }
    }

    private var suggestions: [BuilderActionRow] {
        let key = newActionName.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return [] }
        return b.actions.filter { $0.name.lowercased().hasPrefix(key) && $0.name.lowercased() != key }
    }

    private var actionSheetCard: some View {
        ModalCard(dismiss: { actionSheet = false }) {
            VStack(alignment: .leading, spacing: 7 * s) {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        CardTitle(text: "Add to action")
                        SectionLabel(text: b.selectionCount > 1 ? "\(b.selectionCount) parts selected (+ symmetry)" : b.selectedName + " (+ symmetry)")
                    }
                    Spacer()
                    SmallIconButton(symbol: "xmark") { actionSheet = false }
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 5 * s) {
                        ForEach(Array(b.actions.enumerated()), id: \.element.id) { i, a in
                            actionRow(i, a)
                        }
                        if b.actions.isEmpty {
                            Text("No actions yet: name one below.").font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft)
                        }
                    }
                }
                .frame(maxHeight: max(size.height * 0.34, 70))
                SectionLabel(text: "New action")
                InputField(placeholder: "Name, e.g. Engine 1", text: $newActionName) { addNamed() }
                if !suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4 * s) {
                            ForEach(suggestions) { a in
                                Button {
                                    Haptics.tap()
                                    newActionName = a.name
                                } label: {
                                    Text(a.name).font(Theme.label(9 * s)).foregroundColor(Theme.accent)
                                        .padding(.horizontal, 10 * s).frame(height: 26 * s)
                                        .background(Capsule().fill(Theme.accentWash))
                                        .frame(minHeight: 34).contentShape(Rectangle())
                                }
                                .buttonStyle(BouncyStyle())
                            }
                        }
                    }
                }
                SoftButton(title: nameMatch.map { "Add to “\($0.name)”" } ?? (newActionName.isEmpty ? "New action" : "Create “\(newActionName)”"),
                           symbol: nameMatch == nil ? "plus" : "arrow.turn.down.right", filled: true) { addNamed() }
            }
            .frame(width: min(300 * s, size.width - 40))
        }
    }

    private func actionRow(_ i: Int, _ a: BuilderActionRow) -> some View {
        let inIt = b.selectedActions.contains(a.id)
        return Button {
            Haptics.tap()
            engine.builderEdit { inIt ? $0.unassignSelected(fromAction: a.id) : $0.assignSelected(toAction: a.id) }
        } label: {
            HStack(spacing: 6 * s) {
                NumberBadge(number: i + 1)
                VStack(alignment: .leading, spacing: 0) {
                    Text(a.name).font(Theme.title(10 * s)).foregroundColor(Theme.ink).lineLimit(1)
                    Text(a.count == 1 ? "1 part" : "\(a.count) parts").font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft)
                }
                Spacer(minLength: 4)
                Text(inIt ? "REMOVE" : "ADD").font(Theme.label(8 * s)).foregroundColor(inIt ? Theme.danger : Theme.accent)
                Image(systemName: inIt ? "checkmark.circle.fill" : "plus.circle").font(Theme.icon(15 * s, .semibold))
                    .foregroundColor(inIt ? Theme.good : Theme.accent)
            }
            .padding(.horizontal, 8 * s).frame(minHeight: Theme.minTap)
            .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).fill(inIt ? Theme.accentWash : Theme.inkFaint.opacity(0.4)))
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }

    private func addNamed() {
        let name = newActionName
        engine.builderEdit { $0.assignSelected(toActionNamed: name) }
        newActionName = ""
        Haptics.snap()
    }

    // MARK: pre-launch check

    private var preflightCard: some View {
        ModalCard(dismiss: { preflightShown = false }) {
                VStack(spacing: 8 * s) {
                    Image(systemName: "exclamationmark.triangle.fill").font(Theme.icon(22 * s)).foregroundColor(Theme.warn)
                    if let pf = b.preflight {
                        if pf.tooHeavy {
                            Text("Too heavy to lift off").font(Theme.display(15 * s)).foregroundColor(Theme.ink)
                            Text(String(format: "Liftoff thrust / weight is %.2f (needs above 1.1). Add engines or make it lighter.", pf.twr))
                                .font(Theme.body(10 * s)).foregroundColor(Theme.inkSoft).multilineTextAlignment(.center)
                        }
                        if pf.shortfall > 0 {
                            Text("Your rocket might not reach orbit").font(Theme.display(15 * s)).foregroundColor(Theme.ink)
                            Text("\(GameSettings.deltaV(pf.shortfall)) short: it has \(GameSettings.deltaV(pf.deltaV)), a 275 km orbit needs about \(GameSettings.deltaV(pf.needed)).")
                                .font(Theme.body(10 * s)).foregroundColor(Theme.inkSoft).multilineTextAlignment(.center)
                        }
                    }
                    HStack(spacing: 8 * s) {
                        SoftButton(title: "Back to Builder", symbol: "wrench.and.screwdriver") { preflightShown = false }
                        SoftButton(title: "Launch anyway", symbol: "flame.fill", tint: Theme.warn, filled: true) {
                            preflightShown = false
                            engine.builderLaunch()
                        }
                    }
                }
                .frame(width: min(320 * s, size.width - 40))
        }
    }
}

/// Resize handles over the selected part (full-screen layer, same coordinates as the Metal view).
struct BuilderHandlesLayer: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s
    @State private var active: String? = nil
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(ui.builderHandles) { h in
                Image(systemName: h.id == "height" ? "arrow.up.and.down" : "arrow.left.and.right")
                    .font(Theme.icon(11 * s, .heavy)).foregroundColor(Theme.onAccent)
                    .frame(width: 26 * s, height: 26 * s)
                    .background(Circle().fill(Theme.primaryGradient).shadow(color: Theme.glow, radius: 6))
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { v in
                                let began = active != h.id
                                if began { active = h.id; Haptics.tap() }
                                engine.builderHandleDrag(h.id, translation: v.translation, phase: began ? 0 : 1)
                            }
                            .onEnded { v in
                                active = nil
                                engine.builderHandleDrag(h.id, translation: v.translation, phase: 2)
                            }
                    )
                    .position(x: CGFloat(h.x), y: CGFloat(h.y))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
