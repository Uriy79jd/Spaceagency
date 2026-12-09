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
//
// Layout (organize pass): this file holds the BuilderUI view's state, body, rails and the tool enums; the rest are
// extensions next to it: BuilderUI+Tray (left panels / part grid), +Inspector (PART PROPERTIES), +Stages (stages,
// actions, add-to-action sheet), +Library (launch / save / start chooser / load list), +Preflight (stats strip,
// pre-launch check); BuilderHandlesLayer.swift is the 3-D gizmo overlay. Engine side: Engine/Builder*.swift.

enum LeftTool: Equatable { case menu, add, props, stages, actions }

enum PartCategory: Int, CaseIterable {
    case fuel, engines, structural, coupling, control, payload
    var title: String { ["Fuel tanks", "Engines", "Structural", "Coupling", "Control", "Payload"][rawValue] }
    var symbol: String { ["drop", "flame", "triangle", "link", "dot.radiowaves.left.and.right", "shippingbox"][rawValue] }
}

/// One entry of the part grid.
struct TrayItem: Identifiable {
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
    @Environment(\.uiScale) var s
    @State var tool: LeftTool? = nil
    @State var category: PartCategory = .fuel
    @State private var cleanView = false
    @State var carrying: String? = nil
    @State private var moveMode = true
    // naming / saving / library
    @State var nameDraft = ""
    @State var askName = false
    @State var saveAsMode = false
    @State var confirmOverwrite = false
    @State var showLibrary = false
    @State var library: [CraftEntry] = []
    @State var renameKey: String? = nil
    @State var renameDraft = ""
    @State var deleteKey: String? = nil
    // actions / preflight
    @State var renameActionID: Int? = nil
    @State var actionDraft = ""
    @State var preflightShown = false
    @State var actionSheet = false
    @State var newActionName = ""

    var b: BuilderUIState { ui.builder }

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
            if let t = b.insideTank { insideChip(t) }
            if let t = b.toast { Toast(text: t).allowsHitTesting(false) }
        }
        .animation(Theme.spring, value: b.insideTank)
    }

    /// The camera is inside a tank: interior mounting is on (Builder+Interior). Accent outline chip, no hit testing.
    private func insideChip(_ tank: String) -> some View {
        HStack(spacing: 4 * s) {
            Image(systemName: "cube.transparent").font(Theme.icon(8 * s, .light))
            Text("Inside · " + tank).font(Theme.label(8 * s)).lineLimit(1)
        }
        .foregroundColor(Theme.accent)
        .padding(.horizontal, 9 * s).frame(height: 18 * s)
        .background(Capsule().fill(Theme.accentWash))
        .overlay(Capsule().stroke(Theme.accent.opacity(0.55), lineWidth: 1))
        .shadow(color: Theme.sceneShadow, radius: 2)
        .transition(.opacity.combined(with: .scale(scale: 0.92)))
        .allowsHitTesting(false)
    }
}
