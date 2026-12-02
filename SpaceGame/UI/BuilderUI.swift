import SwiftUI
import UIKit

// BUILDER screen (Mega Bay), Juno: New Origins interaction model (Ren 2026-12-02 13:14, screen recording):
// LEFT RAIL  menu · select more · add part · part properties · symmetry · stages · actions · clean view
//            (Add opens a category column + a 2-column part grid; Properties opens PART PROPERTIES with collapsible
//            sections, "< value >" steppers, thin sliders, tooltips at the bottom centre)
// RIGHT RAIL launch ▶ · frame craft · save · load · exit
// BOTTOM-RIGHT squares: move hand (one-finger drag on a part moves it) · snap link (grid snap) · undo · redo
// 3-D overlay (BuilderHandlesLayer): selection shell + gizmo (cyan cones resize, orange cone rolls, hand / roll /
// copy / delete handles), a draggable selection cursor, attach-point rings while dragging.
// Entering the builder asks: New rocket / Load saved rocket / Continue. All looks come from Theme.swift.

private enum LeftTool: Equatable { case menu, add, props, stages, actions }

private enum PartCategory: Int, CaseIterable {
    case fuel, engines, structural, coupling, control, payload
    var title: String { ["Fuel tanks", "Engines", "Structural", "Coupling", "Control", "Payload"][rawValue] }
    var symbol: String { ["drop", "flame", "triangle", "link", "dot.radiowaves.left.and.right", "shippingbox"][rawValue] }
}

/// One entry of the part grid.
private struct TrayItem: Identifiable {
    let id: String
    let kind: CraftPartKind
    var engine: EngineModel = .raptor3
    var propellant: Propellant = .methalox
    let name: String
    let tip: String
}

struct BuilderUI: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let size: CGSize                       // safe-area container
    @Environment(\.uiScale) private var s
    @State private var tool: LeftTool? = nil
    @State private var category: PartCategory = .fuel
    @State private var cleanView = false
    @State private var carrying: String? = nil
    @State private var moveMode = true
    // naming / saving / library
    @State private var nameDraft = ""
    @State private var askName = false
    @State private var saveAsMode = false
    @State private var confirmOverwrite = false
    @State private var showLibrary = false
    @State private var library: [CraftEntry] = []
    @State private var renameKey: String? = nil
    @State private var renameDraft = ""
    @State private var deleteKey: String? = nil
    // actions / preflight
    @State private var renameActionID: Int? = nil
    @State private var actionDraft = ""
    @State private var preflightShown = false
    @State private var actionSheet = false
    @State private var newActionName = ""

    private var b: BuilderUIState { ui.builder }

    var body: some View {
        ZStack {
            // left: rail + the open tool panel (also the drop-to-delete zone)
            HStack(alignment: .top, spacing: 4 * s) {
                leftRail
                if let t = tool, !cleanView { leftPanel(t).transition(.move(edge: .leading).combined(with: .opacity)) }
            }
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { engine.builderTrayFrame = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, f in engine.builderTrayFrame = f }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            rightRail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            titleBar
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            bottomRight
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

            VStack(spacing: 4 * s) {
                TooltipBar()
                if !cleanView { statStrip }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

            if b.dragging && tool == nil {
                deleteHint.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).allowsHitTesting(false)
            }
            if ui.builderStart { startCard }
            if showLibrary { libraryCard }
            if preflightShown { preflightCard }
            if actionSheet && b.selected != nil { actionSheetCard }
        }
        .animation(Theme.spring, value: tool)
        .animation(Theme.spring, value: b.toast)
        .animation(Theme.spring, value: cleanView)
        .animation(Theme.spring, value: ui.builderStart)
        .animation(Theme.spring, value: showLibrary)
        .onChange(of: b.attachCount) { _, _ in Haptics.snap() }
        .onChange(of: b.selected?.id) { old, new in
            // selecting a part opens its properties (Juno); deselecting closes them
            if new != nil && old == nil && (tool == nil || tool == .props) { tool = .props }
            if new == nil && tool == .props { tool = nil }
        }
        .onAppear { moveMode = engine.builderMoveMode }
        .alert(saveAsMode ? "Save rocket as" : "Name your rocket", isPresented: $askName) {
            TextField("Name", text: $nameDraft)
            Button("Save") { trySave(nameDraft) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Replace “\(nameDraft)”?", isPresented: $confirmOverwrite) {
            Button("Replace", role: .destructive) { engine.builderSave(as: nameDraft) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("A saved rocket already has this name.") }
        .alert("Rename rocket", isPresented: Binding(get: { renameKey != nil }, set: { if !$0 { renameKey = nil } })) {
            TextField("Name", text: $renameDraft)
            Button("Rename") {
                if let k = renameKey {
                    if !engine.builderRenameSaved(key: k, to: renameDraft) { engine.builderEdit { $0.say("That name is taken") } }
                    library = engine.builderLibrary()
                }
                renameKey = nil
            }
            Button("Cancel", role: .cancel) { renameKey = nil }
        }
        .alert("Delete this rocket?", isPresented: Binding(get: { deleteKey != nil }, set: { if !$0 { deleteKey = nil } })) {
            Button("Delete", role: .destructive) {
                if let k = deleteKey { engine.builderDeleteSaved(key: k); library = engine.builderLibrary() }
                deleteKey = nil
            }
            Button("Cancel", role: .cancel) { deleteKey = nil }
        } message: { Text("The saved file is removed. The rocket on the floor stays.") }
        .alert("Rename action", isPresented: Binding(get: { renameActionID != nil }, set: { if !$0 { renameActionID = nil } })) {
            TextField("Name", text: $actionDraft)
            Button("Save") { if let id = renameActionID { engine.builderEdit { $0.renameAction(id, actionDraft) } }; renameActionID = nil }
            Button("Cancel", role: .cancel) { renameActionID = nil }
        }
    }

    // MARK: rails

    private func toggleTool(_ t: LeftTool) {
        tool = tool == t ? nil : t
        cleanView = false
    }

    private var leftRail: some View {
        Rail {
            RailButton(symbol: "line.3.horizontal", active: tool == .menu, tip: "Rocket: new, save, load, exit") { toggleTool(.menu) }
            RailButton(symbol: "cursorarrow", active: b.multiSelect, enabled: b.selected != nil, toggles: true,
                       tip: b.multiSelect ? "Done selecting" : "Select more parts: tap parts to add them to the selection") {
                engine.builderEdit { $0.multiSelect.toggle() }
            }
            RailButton(symbol: "plus.circle", active: tool == .add, tip: "Add part: tap a part to attach it, or drag it onto the rocket") { toggleTool(.add) }
            RailButton(symbol: "slider.horizontal.3", active: tool == .props, enabled: b.selected != nil,
                       tip: "Part properties: size, fuel, engine, style, action group") { toggleTool(.props) }
            RailButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", active: b.symmetryCount > 1,
                       badge: "×\(b.symmetryCount)", tip: "Symmetry: side parts and engine rings are placed \(nextSymmetry)× around") {
                engine.builderEdit { $0.symmetry = nextSymmetry; $0.say("Symmetry ×\(nextSymmetry)") }
            }
            RailButton(symbol: "checklist", active: tool == .stages, tip: "Stages and flight check") { toggleTool(.stages) }
            RailButton(symbol: "bolt.circle", active: tool == .actions, tip: "Action groups: named buttons for flight") { toggleTool(.actions) }
            RailButton(symbol: cleanView ? "eye.slash" : "eye", active: cleanView, toggles: true, tip: "Clean view: hide the panels") {
                cleanView.toggle()
                if cleanView { tool = nil }
            }
        }
    }

    private var nextSymmetry: Int {
        let steps = [1, 2, 3, 4, 6, 8]
        let i = steps.firstIndex(of: b.symmetryCount) ?? 0
        return steps[(i + 1) % steps.count]
    }

    private var rightRail: some View {
        Rail {
            RailButton(symbol: "play.fill", accent: true, tip: b.launchProblem ?? "Launch this rocket") { launchTapped() }
            RailButton(symbol: "viewfinder", tip: "Frame the whole rocket (double tap a part to focus it)") {
                engine.builderFocusOn(nil)
            }
            RailButton(symbol: "square.and.arrow.down", tip: b.hasSaveFile ? "Save “\(b.craftName)”" : "Save: name your rocket") { saveTapped() }
            RailButton(symbol: "folder", tip: "Load a saved rocket") { openLibrary() }
            RailButton(symbol: "xmark", tip: "Exit to the title screen (your rocket is kept)") { engine.showMenu() }
        }
    }

    private var bottomRight: some View {
        HStack(spacing: 3 * s) {
            SquareToggle(symbol: "hand.raised", active: moveMode,
                         tip: moveMode ? "Move off: dragging always turns the camera" : "Move on: drag a part to move it") {
                moveMode.toggle()
                engine.builderMoveMode = moveMode
            }
            SquareToggle(symbol: "link", active: b.gridSnap,
                         tip: b.gridSnap ? "Free placement: exact positions" : "Snap: 15° steps, 0.25 m heights") {
                engine.builderEdit { $0.gridSnap.toggle() }
            }
            SquareToggle(symbol: "arrow.uturn.backward", enabled: b.canUndo, toggles: false, tip: "Undo") { engine.builderEdit { $0.undo() } }
            SquareToggle(symbol: "arrow.uturn.forward", enabled: b.canRedo, toggles: false, tip: "Redo") { engine.builderEdit { $0.redo() } }
        }
        .padding(.trailing, (Theme.railWidth + 6) * s)
    }

    private var titleBar: some View {
        VStack(spacing: 3 * s) {
            Button {
                Haptics.tap()
                saveAsMode = false
                nameDraft = b.craftName
                askName = true
            } label: {
                HStack(spacing: 4 * s) {
                    Text(b.craftName).font(Theme.title(10 * s)).foregroundColor(Theme.onScene).lineLimit(1)
                    if b.unsaved {
                        Circle().fill(Theme.warn).frame(width: 5 * s, height: 5 * s)
                    }
                    Image(systemName: "pencil").font(Theme.icon(8 * s, .light)).foregroundColor(Theme.onSceneSoft)
                }
                .shadow(color: Theme.sceneShadow, radius: 2)
                .frame(maxWidth: 220 * s)
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let t = b.toast { Toast(text: t).allowsHitTesting(false) }
        }
    }

    // MARK: left panels

    @ViewBuilder private func leftPanel(_ t: LeftTool) -> some View {
        switch t {
        case .menu: menuPanel
        case .add: addPanel
        case .props: propsPanel
        case .stages: stagesPanel
        case .actions: actionsPanel
        }
    }

    private var menuPanel: some View {
        SidePanel(title: "Rocket", width: 170, close: { tool = nil }) {
            VStack(spacing: 3 * s) {
                SoftButton(title: "New rocket", symbol: "doc.badge.plus", tint: Theme.ink) {
                    tool = nil
                    engine.builderStartNew()
                }
                SoftButton(title: "Load…", symbol: "folder", tint: Theme.ink) { tool = nil; openLibrary() }
                SoftButton(title: "Save", symbol: "square.and.arrow.down", tint: Theme.ink) { tool = nil; saveTapped() }
                SoftButton(title: "Save as…", symbol: "square.and.arrow.down.on.square", tint: Theme.ink) {
                    tool = nil
                    saveAsMode = true
                    nameDraft = b.craftName
                    askName = true
                }
                SoftButton(title: "Exit to title", symbol: "xmark", tint: Theme.inkSoft) { engine.showMenu() }
            }
        }
    }

    // add part: category column + 2-column grid (tap = attach at the next free spot, drag out = carry and snap)

    private var items: [TrayItem] {
        switch category {
        case .fuel:
            return Propellant.allCases.map { TrayItem(id: "tank." + $0.rawValue, kind: .tank, propellant: $0, name: $0.name,
                                                      tip: "\($0.name) tank (\($0.detail)): drag the handles to resize") }
        case .engines:
            return EngineModel.allCases.map { TrayItem(id: $0.rawValue, kind: .engine, engine: $0, propellant: $0.propellant, name: $0.name,
                                                       tip: "\($0.name): \($0.vacuumOptimised ? "vacuum" : "sea-level") \($0.propellant.name) engine. Goes under a tank") }
        case .structural:
            return [TrayItem(id: "nose", kind: .noseCone, name: "Nose cone", tip: "Nose cone: caps the top of a stack"),
                    TrayItem(id: "fairing", kind: .fairing, name: "Fairing", tip: "Fairing: protects the payload, separates in space")]
        case .coupling:
            return [TrayItem(id: "decoupler", kind: .decoupler, name: "Decoupler", tip: "Decoupler: splits the rocket into stages"),
                    TrayItem(id: "interstage", kind: .interstage, name: "Interstage", tip: "Interstage: separates stages and houses the upper engine")]
        case .control:
            return [TrayItem(id: "rcs", kind: .rcs, name: "RCS", tip: "RCS thrusters: turn the craft when the engines are off")]
        case .payload:
            return [TrayItem(id: "payload", kind: .payload, name: "Payload", tip: "Payload: what you deliver to orbit. Set its mass in properties")]
        }
    }

    private var addPanel: some View {
        HStack(alignment: .top, spacing: 0) {
            // category column
            VStack(spacing: 2 * s) {
                ForEach(PartCategory.allCases, id: \.rawValue) { c in
                    RailButton(symbol: c.symbol, active: category == c, tip: c.title) { category = c }
                }
            }
            .padding(.vertical, 5 * s)
            .frame(width: Theme.railWidth * s)
            Rectangle().fill(Theme.divider).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    CardTitle(text: category.title)
                    Spacer(minLength: 2)
                    SmallIconButton(symbol: "xmark") { tool = nil }.frame(height: 24 * s)
                }
                .padding(.leading, 7 * s)
                .frame(height: 26 * s)
                Rectangle().fill(Theme.divider).frame(height: 1)
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: [GridItem(.fixed(50 * s), spacing: 4 * s), GridItem(.fixed(50 * s), spacing: 4 * s)], spacing: 4 * s) {
                        ForEach(items) { it in tile(it) }
                    }
                    .padding(5 * s)
                }
                Text(b.dragging ? "Drop here to delete" : "Tap to attach · drag onto the rocket")
                    .font(Theme.body(6.5 * s)).foregroundColor(b.dragging ? Theme.danger : Theme.inkSoft)
                    .padding(.horizontal, 5 * s).padding(.bottom, 4 * s)
                    .frame(width: 108 * s)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 112 * s)
        }
        .frame(maxHeight: size.height - 52 * s)
        .background(Theme.panel(Theme.cardRadius * s))
    }

    private func tile(_ it: TrayItem) -> some View {
        PartTile(kind: it.kind, engine: it.kind == .engine ? it.engine : nil,
                 dot: it.kind == .tank ? Theme.fuel(it.propellant.name) : nil, name: it.name, carrying: carrying == it.id)
            .contentShape(Rectangle())
            .onTapGesture {
                Haptics.tap()
                Tooltips.shared.show(it.tip)
                add(it)
            }
            // drag sideways out of the grid = carry the part into the bay (vertical drags keep scrolling)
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

    private var deleteHint: some View {
        VStack(spacing: 3 * s) {
            Image(systemName: "trash").font(Theme.icon(13 * s, .light))
            Text("DROP\nTO\nDELETE").font(Theme.label(6 * s)).tracking(0.6).multilineTextAlignment(.center)
        }
        .foregroundColor(Theme.danger)
        .frame(width: Theme.railWidth * s)
        .padding(.vertical, 8 * s)
        .background(Theme.panel(Theme.cardRadius * s))
    }

    // MARK: PART PROPERTIES

    private var propsPanel: some View {
        SidePanel(title: "Part properties", width: 196, close: { tool = nil }) {
            if let p = b.selected {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 5 * s) { properties(p) }
                        .padding(.bottom, 4 * s)
                }
                .frame(maxHeight: size.height - 70 * s)
            } else {
                Text("Tap a part to see its properties.").font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft)
                    .padding(.vertical, 6 * s)
            }
        }
    }

    @ViewBuilder private func properties(_ p: CraftPart) -> some View {
        // header: name, mass, stage, activation group
        HStack(spacing: 6 * s) {
            PartGlyph(kind: p.kind, engine: p.engine).frame(width: 22 * s, height: 22 * s)
            Text(b.selectedName).font(Theme.title(10 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if b.selectionCount > 1 {
                Text("+\(b.selectionCount - 1)").font(Theme.number(8 * s)).foregroundColor(Theme.accent)
            }
        }
        .padding(.horizontal, 5 * s).frame(height: 26 * s)
        .background(RoundedRectangle(cornerRadius: 3 * s).fill(Theme.cardStrong))
        PropRow(k: "Mass", v: GameSettings.mass(b.selectedMass), tip: "Wet mass of this part (propellant included)")
        PropRow(k: "Stage", v: "\(b.selectedStage)", tip: "Stage 1 fires first; decouplers and interstages start a new stage")
        if b.selectedActionable {
            let opts: [BuilderActionRow?] = [nil] + b.actions.map { Optional($0) }
            let curID: Int? = b.selectedActions.first
            let curIdx: Int = opts.firstIndex { $0?.id == curID } ?? 0
            PropStepper(title: "Action group", value: opts[curIdx]?.name ?? "None", tint: curID == nil ? Theme.inkSoft : Theme.accent,
                        tip: b.actions.isEmpty ? "Make an action group with “Add to action…” below" : "Fire / toggle this part from a named button in flight") { d in
                let n = opts.count
                let next = opts[((curIdx + d) % n + n) % n]
                engine.builderEdit { $0.setActivation(next?.id) }
            }
        }
        if p.kind.resizableHeight || p.kind.resizableDiameter {
            PropSection("Resizable part") {
                if p.kind.resizableHeight {
                    PropSlider(title: p.kind == .tank ? "Barrel length" : "Length", valueText: GameSettings.length(p.height), value: p.height,
                               range: 0.5...80, tip: "Length. You can also drag the cyan cone at the top of the part") { v, ph in
                        engine.builderEdit { b in liveEdit(b, ph) { b.setHeight(v, live: true) } }
                    }
                }
                if p.kind.resizableDiameter {
                    PropSlider(title: "Diameter", valueText: GameSettings.length(p.diameter), value: p.diameter,
                               range: 0.6...15, tip: "Diameter. You can also drag the cyan cone at the side of the part") { v, ph in
                        engine.builderEdit { b in liveEdit(b, ph) { b.setDiameter(v, live: true) } }
                    }
                }
            }
        }
        if p.kind == .tank { tankSection(p) }
        if p.kind == .engine, let e = p.engine { engineSection(p, e) }
        if p.kind == .payload {
            PropSection("Payload") {
                PropSlider(title: "Payload mass", valueText: GameSettings.mass(p.payloadMass), value: p.payloadMass / 1000,
                           range: 0.1...150, tip: "What the rocket carries to orbit") { v, _ in engine.builderEdit { $0.setPayloadMass(v * 1000) } }
            }
        }
        if [.tank, .noseCone, .fairing, .interstage].contains(p.kind) {
            PropSection("Part style", open: false) {
                let finishes: [PartFinish?] = [nil] + PartFinish.allCases.map { Optional($0) }
                let i: Int = finishes.firstIndex { $0 == p.finish } ?? 0
                PropStepper(title: "Finish", value: p.finish?.name ?? "Automatic",
                            tip: "Skin finish (looks only). Automatic = by propellant for tanks, stainless otherwise") { d in
                    let n = finishes.count
                    let f = finishes[((i + d) % n + n) % n]
                    engine.builderEdit { $0.setFinish(f) }
                }
            }
        }
        PropSection("Additional settings", open: b.selectedActionable) {
            if b.selectedActionable {
                let names: [String] = b.actions.filter { b.selectedActions.contains($0.id) }.map { $0.name }
                if !names.isEmpty {
                    Text("In " + names.joined(separator: ", ")).font(Theme.body(8 * s)).foregroundColor(Theme.good)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SoftButton(title: b.selectionCount > 1 ? "Add \(b.selectionCount) parts to action…" : "Add to action…", symbol: "bolt.circle") {
                    newActionName = ""
                    actionSheet = true
                }
                SoftButton(title: b.multiSelect ? "Done selecting (\(b.selectionCount))" : "Select more parts", symbol: "cursorarrow",
                           tint: b.multiSelect ? Theme.good : Theme.accent, filled: b.multiSelect) {
                    engine.builderEdit { $0.multiSelect.toggle() }
                }
                if b.multiSelect {
                    Text("Tap more parts to add them (tap again to drop one).").font(Theme.body(7.5 * s))
                        .foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 3 * s) {
                SoftButton(title: "−15°", symbol: "rotate.left", tint: Theme.ink) { engine.builderEdit { $0.roll(by: -Double.pi / 12) }; Tooltips.shared.show("Roll the part 15° around its axis") }
                SoftButton(title: "+15°", symbol: "rotate.right", tint: Theme.ink) { engine.builderEdit { $0.roll(by: Double.pi / 12) }; Tooltips.shared.show("Roll the part 15° around its axis") }
            }
            HStack(spacing: 3 * s) {
                SoftButton(title: "Copy", symbol: "plus.square.on.square", tint: Theme.ink) { engine.builderEdit { $0.duplicateSelected() } }
                SoftButton(title: "Delete", symbol: "trash", tint: Theme.danger) { engine.builderEdit { $0.deleteSelected() } }
            }
        }
    }

    @ViewBuilder private func tankSection(_ p: CraftPart) -> some View {
        PropSection("Tank") {
            let props = Propellant.allCases
            let i: Int = props.firstIndex(of: p.propellant) ?? 0
            PropStepper(title: "Propellant", value: p.propellant.name, tint: Theme.fuel(p.propellant.name),
                        tip: "\(p.propellant.detail). Engines and tanks of this stage switch together") { d in
                let n = props.count
                engine.builderEdit { $0.setPropellant(props[((i + d) % n + n) % n]) }
            }
            PropStepper(title: "Aft skirt", value: GameSettings.length(p.aftSkirt), tip: "Skirt below the tank: engines hang inside it") { d in
                engine.builderEdit { $0.setSkirts(aft: p.aftSkirt + 0.5 * Double(d)) }
            }
            PropStepper(title: "Forward skirt", value: GameSettings.length(p.forwardSkirt), tip: "Skirt above the tank") { d in
                engine.builderEdit { $0.setSkirts(forward: p.forwardSkirt + 0.5 * Double(d)) }
            }
            PropRow(k: "Propellant", v: GameSettings.mass(b.selectedProp), tint: Theme.fuel(p.propellant.name),
                    tip: "Mixed tank, common bulkhead, O/F \(String(format: "%.2f", p.propellant.mixtureRatio))")
            PropRow(k: "Dry mass", v: GameSettings.mass(p.dryMass))
        }
    }

    @ViewBuilder private func engineSection(_ p: CraftPart, _ e: EngineModel) -> some View {
        PropSection("Engine") {
            PropStepper(title: "Engine", value: e.name, tip: "Engine model. The tanks feeding it switch to its propellant") { d in
                engine.builderEdit { $0.stepEngine(d) }
            }
            PropStepper(title: "Nozzle", value: e.vacuumOptimised ? "Vacuum" : "Sea level",
                        tip: "Vacuum nozzles are far more efficient in space but weak at sea level") { _ in
                let want: EngineModel = e.vacuumOptimised ? seaLevelOf(e) : vacuumOf(e)
                engine.builderEdit { $0.setEngine(want) }
            }
            PropRow(k: "Propellant", v: e.propellant.name, tint: Theme.fuel(e.propellant.name))
            let full: Double = e.def.maxGimbalDeg
            let lim: Double = p.gimbalLimit ?? full
            if full > 0 {
                PropSlider(title: "Gimbal range", valueText: String(format: "%.1f°", lim), value: lim, range: 0...full,
                           tip: "How far the engine can swivel to steer. 0° = fixed") { v, ph in
                    engine.builderEdit { b in liveEdit(b, ph) { b.setGimbalLimit(v, live: true) } }
                }
            }
            PropRow(k: "Thrust SL / vac", v: "\(GameSettings.force(b.selectedThrustSL)) / \(GameSettings.force(b.selectedThrustVac))")
            PropRow(k: "Isp SL / vac", v: String(format: "%.0f / %.0f s", b.selectedIspSL, b.selectedIspVac),
                    tip: "Efficiency: higher Isp = more Δv from the same propellant")
            PropRow(k: "Exit Ø · length", v: String(format: "%.2f · %.1f m", e.def.exitDiameterM, e.def.heightM))
        }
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

    // MARK: stages / actions

    private var stagesPanel: some View {
        SidePanel(title: "Stages", width: 196, close: { tool = nil }) {
            VStack(alignment: .leading, spacing: 4 * s) {
                Text("Stage 1 fires first (bottom).").font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft)
                ForEach(b.stages.reversed()) { st in
                    HStack(spacing: 6 * s) {
                        NumberBadge(number: st.id + 1, tint: Theme.fuel(st.propellant), size: 18)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(st.engines)× \(st.engineName)").font(Theme.label(8.5 * s)).foregroundColor(Theme.ink).lineLimit(1)
                            Text(String(format: "%@ · TWR %.2f · %.0f s", GameSettings.deltaV(st.deltaV), st.twr, st.burn))
                                .font(Theme.number(7.5 * s)).monospacedDigit().foregroundColor(Theme.inkSoft).lineLimit(1)
                        }
                    }
                }
                Rectangle().fill(Theme.divider).frame(height: 1)
                if let pf = b.preflight {
                    PropRow(k: "Δv total", v: GameSettings.deltaV(pf.deltaV), tint: pf.shortfall > 0 ? Theme.warn : Theme.good)
                    PropRow(k: "Needed for 275 km", v: GameSettings.deltaV(pf.needed))
                    PropRow(k: "Liftoff TWR", v: String(format: "%.2f", pf.twr), tint: pf.tooHeavy ? Theme.warn : Theme.good)
                }
                if let p = b.launchProblem {
                    Text(p).font(Theme.body(8 * s)).foregroundColor(Theme.warn).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var actionsPanel: some View {
        SidePanel(title: "Action groups", width: 200, close: { tool = nil }) {
            VStack(alignment: .leading, spacing: 4 * s) {
                if b.actions.isEmpty {
                    Text("Select a part, then “Add to action…” in its properties. Each group becomes a button in flight.")
                        .font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 5 * s) {
                        ForEach(Array(b.actions.enumerated()), id: \.element.id) { i, a in
                            VStack(alignment: .leading, spacing: 1 * s) {
                                HStack(spacing: 2) {
                                    NumberBadge(number: i + 1)
                                    Button {
                                        Haptics.tap()
                                        actionDraft = a.name
                                        renameActionID = a.id
                                    } label: {
                                        Text(a.name).font(Theme.title(9 * s)).foregroundColor(Theme.ink).lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                    Text("\(a.count)").font(Theme.number(7.5 * s)).foregroundColor(Theme.inkSoft)
                                    Spacer(minLength: 2)
                                    SmallIconButton(symbol: "chevron.up") { engine.builderEdit { $0.moveAction(a.id, by: -1) } }
                                    SmallIconButton(symbol: "chevron.down") { engine.builderEdit { $0.moveAction(a.id, by: 1) } }
                                    SmallIconButton(symbol: "trash") { engine.builderEdit { $0.removeAction(a.id) } }
                                }
                                ForEach(a.parts) { p in
                                    HStack {
                                        Text("· " + p.name).font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
                                        Spacer()
                                        SmallIconButton(symbol: "minus.circle") { engine.builderEdit { $0.unassign(p.id, fromAction: a.id) } }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: size.height - 110 * s)
            }
        }
    }

    // MARK: stats strip (bottom centre)

    private var statStrip: some View {
        HStack(spacing: 0) {
            stat("Mass", GameSettings.mass(b.totalMassT * 1000), Theme.ink)
            divider
            stat("TWR", String(format: "%.2f", b.liftoffTWR), b.liftoffTWR < 1.1 ? Theme.warn : Theme.ink)
            divider
            stat("Δv", GameSettings.deltaV(b.deltaV), (b.preflight?.shortfall ?? 0) > 0 ? Theme.warn : Theme.ink)
            divider
            stat("Height", GameSettings.length(b.heightM), Theme.ink)
            divider
            stat("Parts", "\(b.partCount)", Theme.ink)
        }
        .padding(.horizontal, 4 * s)
        .frame(height: 28 * s)
        .background(Theme.panel(Theme.tileRadius * s))
        .overlay(alignment: .top) {
            if let p = b.launchProblem {
                Text(p).font(Theme.label(7.5 * s)).foregroundColor(Theme.warn).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 6 * s).frame(height: 16 * s)
                    .background(Theme.panel(3 * s))
                    .offset(y: -18 * s)
                    .allowsHitTesting(false)
            }
        }
        .padding(.bottom, 2 * s)
    }

    private var divider: some View { Rectangle().fill(Theme.divider).frame(width: 1, height: 16 * s) }

    private func stat(_ k: String, _ v: String, _ tint: Color) -> some View {
        VStack(spacing: 0) {
            Text(k.uppercased()).font(Theme.label(5.8 * s)).tracking(0.8).foregroundColor(Theme.inkSoft)
            Text(v).font(Theme.number(9.5 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 7 * s)
    }

    // MARK: launch / save / load

    private func launchTapped() {
        if let p = b.launchProblem {
            // was a silently disabled button: say why instead
            engine.builderEdit { $0.say(p) }
            tool = .stages
            return
        }
        if b.preflight?.ok == true { engine.builderLaunch() } else { preflightShown = true }
    }

    private func saveTapped() {
        if b.hasSaveFile {
            engine.builderSave(as: nil)
        } else {
            saveAsMode = false
            nameDraft = b.craftName
            askName = true
        }
    }

    private func trySave(_ name: String) {
        let n = CraftStore.clean(name)
        nameDraft = n
        if engine.builder.saveWouldOverwrite(n) {
            confirmOverwrite = true
        } else {
            engine.builderSave(as: n)
        }
    }

    private func openLibrary() {
        library = engine.builderLibrary()
        showLibrary = true
    }

    // MARK: start chooser (entering the builder)

    private var startCard: some View {
        ModalCard(dismiss: { engine.builderContinue() }) {
            VStack(alignment: .leading, spacing: 6 * s) {
                CardTitle(text: "Mega Bay")
                Text("What are we building?").font(Theme.title(12 * s)).foregroundColor(Theme.ink)
                HStack(spacing: 6 * s) {
                    startOption("New rocket", "Start from an empty build stand", "doc.badge.plus") { engine.builderStartNew() }
                    startOption("Load saved rocket", "Your designs and the TSR preset", "folder") {
                        engine.builderContinue()
                        openLibrary()
                    }
                }
                if b.partCount > 0 {
                    Button {
                        Haptics.tap()
                        engine.builderContinue()
                    } label: {
                        HStack(spacing: 5 * s) {
                            Image(systemName: "arrow.uturn.forward").font(Theme.icon(10 * s, .light))
                            Text("Continue “\(b.craftName)”").font(Theme.label(9 * s)).lineLimit(1)
                            Text("\(b.partCount) parts").font(Theme.number(8 * s)).foregroundColor(Theme.inkSoft)
                            Spacer(minLength: 0)
                            if b.unsaved { Text("unsaved").font(Theme.label(7 * s)).foregroundColor(Theme.warn) }
                        }
                        .foregroundColor(Theme.ink)
                        .padding(.horizontal, 8 * s).frame(height: 30 * s)
                        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s).fill(Theme.cardStrong))
                        .frame(minHeight: Theme.minTap).contentShape(Rectangle())
                    }
                    .buttonStyle(BouncyStyle())
                }
            }
            .frame(width: min(330 * s, size.width - 40))
        }
    }

    private func startOption(_ title: String, _ sub: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 3 * s) {
                Image(systemName: symbol).font(Theme.icon(18 * s, .light)).foregroundColor(Theme.accent)
                Text(title).font(Theme.title(10.5 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                Text(sub).font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(2)
            }
            .padding(8 * s)
            .frame(maxWidth: .infinity, minHeight: 78 * s, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s).fill(Theme.cardStrong)
                .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s).strokeBorder(Theme.cardStroke, lineWidth: 1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }

    // MARK: load list

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private var libraryCard: some View {
        ModalCard(dismiss: { showLibrary = false }) {
            VStack(alignment: .leading, spacing: 5 * s) {
                HStack {
                    CardTitle(text: "Load rocket")
                    Spacer()
                    SmallIconButton(symbol: "xmark") { showLibrary = false }
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 3 * s) {
                        ForEach(library) { e in libraryRow(e) }
                    }
                }
                .frame(maxHeight: max(size.height - 120 * s, 120))
            }
            .frame(width: min(380 * s, size.width - 40))
        }
    }

    private func libraryRow(_ e: CraftEntry) -> some View {
        HStack(spacing: 4 * s) {
            Button {
                Haptics.tap()
                showLibrary = false
                engine.builderLoad(key: e.id)
            } label: {
                HStack(spacing: 6 * s) {
                    Image(systemName: e.builtIn ? "star" : "doc").font(Theme.icon(11 * s, .light))
                        .foregroundColor(e.builtIn ? Theme.warn : Theme.accent).frame(width: 16 * s)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 4 * s) {
                            Text(e.name).font(Theme.title(9.5 * s)).foregroundColor(Theme.ink).lineLimit(1)
                            if e.builtIn { Text("PRESET").font(Theme.label(6 * s)).tracking(0.8).foregroundColor(Theme.warn) }
                        }
                        Text(String(format: "%d parts · %@ · Δv %@", e.partCount, GameSettings.mass(e.massKg), GameSettings.deltaV(e.deltaV))
                             + (e.date.map { " · " + BuilderUI.dateFmt.string(from: $0) } ?? ""))
                            .font(Theme.number(7 * s)).foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: Theme.minTap)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !e.builtIn {
                SmallIconButton(symbol: "pencil") { renameDraft = e.name; renameKey = e.id }
            }
            SmallIconButton(symbol: "plus.square.on.square") {
                if let n = engine.builderDuplicateSaved(key: e.id) { engine.builderEdit { $0.say("Copied as “\(n)”") } }
                library = engine.builderLibrary()
            }
            if !e.builtIn {
                SmallIconButton(symbol: "trash", tint: Theme.danger) { deleteKey = e.id }
            }
        }
        .padding(.horizontal, 6 * s)
        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s).fill(Theme.cardStrong))
    }

    // MARK: add-to-action sheet (existing actions first: tap = add / remove; then "New action" with suggestions)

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
            VStack(alignment: .leading, spacing: 6 * s) {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        CardTitle(text: "Add to action")
                        SectionLabel(text: b.selectionCount > 1 ? "\(b.selectionCount) parts selected (+ symmetry)" : b.selectedName + " (+ symmetry)")
                    }
                    Spacer()
                    SmallIconButton(symbol: "xmark") { actionSheet = false }
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 3 * s) {
                        ForEach(Array(b.actions.enumerated()), id: \.element.id) { i, a in actionRow(i, a) }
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
                                    Text(a.name).font(Theme.label(8.5 * s)).foregroundColor(Theme.accent)
                                        .padding(.horizontal, 8 * s).frame(height: 22 * s)
                                        .background(RoundedRectangle(cornerRadius: 3 * s).fill(Theme.accentWash))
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
            .frame(width: min(290 * s, size.width - 40))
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
                    Text(a.name).font(Theme.title(9.5 * s)).foregroundColor(Theme.ink).lineLimit(1)
                    Text(a.count == 1 ? "1 part" : "\(a.count) parts").font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft)
                }
                Spacer(minLength: 4)
                Text(inIt ? "REMOVE" : "ADD").font(Theme.label(7.5 * s)).tracking(0.6).foregroundColor(inIt ? Theme.danger : Theme.accent)
                Image(systemName: inIt ? "checkmark.square.fill" : "plus.square").font(Theme.icon(13 * s, .light))
                    .foregroundColor(inIt ? Theme.good : Theme.accent)
            }
            .padding(.horizontal, 7 * s).frame(minHeight: Theme.minTap)
            .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous).fill(inIt ? Theme.accentWash : Theme.cardStrong))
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
            VStack(spacing: 7 * s) {
                Image(systemName: "exclamationmark.triangle").font(Theme.icon(18 * s, .light)).foregroundColor(Theme.warn)
                if let pf = b.preflight {
                    if pf.tooHeavy {
                        Text("Too heavy to lift off").font(Theme.display(12 * s)).foregroundColor(Theme.ink)
                        Text(String(format: "Liftoff thrust / weight is %.2f (needs above 1.1). Add engines or make it lighter.", pf.twr))
                            .font(Theme.body(9 * s)).foregroundColor(Theme.inkSoft).multilineTextAlignment(.center)
                    }
                    if pf.shortfall > 0 {
                        Text("Your rocket might not reach orbit").font(Theme.display(12 * s)).foregroundColor(Theme.ink)
                        Text("\(GameSettings.deltaV(pf.shortfall)) short: it has \(GameSettings.deltaV(pf.deltaV)), a 275 km orbit needs about \(GameSettings.deltaV(pf.needed)).")
                            .font(Theme.body(9 * s)).foregroundColor(Theme.inkSoft).multilineTextAlignment(.center)
                    }
                }
                HStack(spacing: 6 * s) {
                    SoftButton(title: "Back to builder", symbol: "wrench.and.screwdriver", tint: Theme.ink) { preflightShown = false }
                    SoftButton(title: "Launch anyway", symbol: "play.fill", tint: Theme.warn, filled: true) {
                        preflightShown = false
                        engine.builderLaunch()
                    }
                }
            }
            .frame(width: min(300 * s, size.width - 40))
        }
    }
}

/// 3-D overlay layer (full screen, same coordinates as the Metal view): the selection gizmo (cyan cones resize,
/// orange cone rolls, hand = move, roll / copy / delete handles), attach-point rings while dragging, and the
/// draggable selection cursor (drop it over a part to select it).
struct BuilderHandlesLayer: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s
    @State private var active: String? = nil
    @State private var rollStart: CGFloat? = nil
    @State private var movingPart = false
    @State private var cursor: CGPoint? = nil
    @State private var cursorDrag: CGSize = .zero
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // attach points while dragging a part
                ForEach(ui.builderNodes) { n in
                    Circle().strokeBorder(n.on ? Theme.good : Theme.accent, lineWidth: n.on ? 2 : 1.2)
                        .background(Circle().fill((n.on ? Theme.good : Theme.accent).opacity(0.18)))
                        .frame(width: (n.on ? 18 : 13) * s, height: (n.on ? 18 : 13) * s)
                        .position(x: CGFloat(n.x), y: CGFloat(n.y))
                        .allowsHitTesting(false)
                }
                // resize cones (cyan): height at the top, diameter at the side
                ForEach(ui.builderHandles) { h in
                    GizmoCone(tint: Theme.accent, angle: h.id == "height" ? 0 : 90)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                .onChanged { v in
                                    let began = active != h.id
                                    if began { active = h.id; Haptics.tap(); Tooltips.shared.show(h.id == "height" ? "Drag to change the length" : "Drag to change the diameter") }
                                    engine.builderHandleDrag(h.id, translation: v.translation, phase: began ? 0 : 1)
                                }
                                .onEnded { v in
                                    active = nil
                                    engine.builderHandleDrag(h.id, translation: v.translation, phase: 2)
                                }
                        )
                        .position(x: CGFloat(h.x), y: CGFloat(h.y) + (h.id == "height" ? -10 : 0))
                }
                if let g = ui.builderGizmo { gizmo(g) }
                selectionCursor(geo.size)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private func gizmo(_ g: BuilderGizmo) -> some View {
        let cx = CGFloat(g.x), cy = CGFloat(g.y)
        let off: CGFloat = 26 * s
        // white move arrow + orange roll cone on the left of the part
        Image(systemName: "arrow.up").font(Theme.icon(14 * s, .light)).foregroundColor(Theme.onScene)
            .shadow(color: Theme.sceneShadow, radius: 2)
            .position(x: cx, y: cy - min(CGFloat(g.halfH) * 0.4, 40 * s))
            .allowsHitTesting(false)
        GizmoCone(tint: Theme.warn, angle: -90)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { v in
                    // horizontal drag rolls the part in 15° detents
                    let start = rollStart ?? 0
                    if rollStart == nil { rollStart = 0; Tooltips.shared.show("Drag sideways to roll the part (15° steps)") }
                    let steps = Int(((v.translation.width - start) / 28).rounded(.towardZero))
                    if steps != 0 {
                        engine.builderEdit { $0.roll(by: Double(steps) * Double.pi / 12) }
                        Haptics.detent(0.6)
                        rollStart = start + CGFloat(steps) * 28
                    }
                }
                .onEnded { _ in rollStart = nil })
            .position(x: cx - off - 8 * s, y: cy)
        // handle cluster under-right of the part centre: move (drag), roll, copy, delete
        HStack(spacing: 3 * s) {
            GizmoIcon(symbol: "hand.raised", tint: Theme.accent)
                .frame(width: 36, height: 36).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { v in
                        if !movingPart {
                            movingPart = engine.builderGizmoMoveBegan()
                            if movingPart { Tooltips.shared.show("Drag the part onto a node or a tank side, release to attach") }
                        }
                        if movingPart { engine.builderPanMoved(to: v.location, overTray: engine.builderTrayFrame.contains(v.location)) }
                    }
                    .onEnded { v in
                        if movingPart { engine.builderPanEnded(overTray: engine.builderTrayFrame.contains(v.location)) }
                        movingPart = false
                    })
            gizmoButton("rotate.right", "Roll +15°") { engine.builderEdit { $0.roll(by: Double.pi / 12) } }
            gizmoButton("plus.square.on.square", "Copy this part") { engine.builderEdit { $0.duplicateSelected() } }
            gizmoButton("trash", "Delete this part", tint: Theme.danger) { engine.builderEdit { $0.deleteSelected() } }
        }
        .position(x: cx + off + 58 * s, y: cy + off)
    }

    private func gizmoButton(_ sym: String, _ tip: String, tint: Color = Theme.ink, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            Tooltips.shared.show(tip)
            action()
        } label: {
            GizmoIcon(symbol: sym, tint: tint).frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }

    /// Juno's selection cursor: drag it anywhere and drop it over a part to select it (tapping a part works too).
    private func selectionCursor(_ size: CGSize) -> some View {
        let base: CGPoint = cursor ?? CGPoint(x: size.width * 0.74, y: size.height * 0.56)
        let p = CGPoint(x: min(max(base.x + cursorDrag.width, 30), size.width - 30),
                        y: min(max(base.y + cursorDrag.height, 30), size.height - 30))
        return ZStack {
            Image(systemName: "hexagon.fill").font(Theme.icon(26 * s)).foregroundColor(Theme.card)
            Image(systemName: "hexagon").font(Theme.icon(26 * s, .light)).foregroundColor(Theme.cardStroke)
            Image(systemName: "cursorarrow").font(Theme.icon(12 * s, .regular)).foregroundColor(Theme.ink)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1)
            .onChanged { v in
                if cursorDrag == .zero { Haptics.tap(); Tooltips.shared.show("Drop the cursor over a part to select it") }
                cursorDrag = v.translation
            }
            .onEnded { v in
                let end = CGPoint(x: min(max(base.x + v.translation.width, 30), size.width - 30),
                                  y: min(max(base.y + v.translation.height, 30), size.height - 30))
                cursor = end
                cursorDrag = .zero
                // the arrow tip sits at the upper-left of the hexagon
                engine.tap(at: CGPoint(x: end.x - 4 * s, y: end.y - 6 * s))
            })
        .position(p)
    }
}
