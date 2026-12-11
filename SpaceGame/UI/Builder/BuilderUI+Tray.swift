// BuilderUI+Tray.swift — the left tool panels opened from the left rail: menu, the Add-part tray (category column +
// 2-column part grid, tap = quick add, drag = carry in), and the panel switch (leftPanel).
// Depends on: BuilderUI state (BuilderUI.swift), LeftTool / PartCategory / TrayItem, GameEngine builder API, Theme.
// Moved verbatim from BuilderUI.swift (organize pass); no behaviour change. Looks come from UI/Theme.

import SwiftUI
import UIKit

extension BuilderUI {

    // MARK: left panels

    @ViewBuilder func leftPanel(_ t: LeftTool) -> some View {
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
                    TrayItem(id: "fairing", kind: .fairing, name: "Fairing", tip: "Fairing: protects the payload, separates in space"),
                    TrayItem(id: "landingLeg", kind: .landingLeg, name: "Landing leg",
                             tip: "Landing leg: folds against the hull, swings down for landing. Put 3 or 4 near the bottom of a booster"),
                    TrayItem(id: "catchPin", kind: .catchPin, name: "Catch pin",
                             tip: "Catch pin: the tower's arms catch the booster here. Pins below half the booster's height make it tip over"),
                    TrayItem(id: "heatTiles", kind: .tank, heatTiles: true, name: "Heat tiles",
                             tip: "Heat tiles: drop them on one side of any part and that whole side of the rocket gets tiled (tanks, cabins, nose, flaps). Tap to tile the side facing you"),
                    TrayItem(id: "flap", kind: .flap, name: "Body flap",
                             tip: "Body flap: steers a belly-first fall back through the air. Goes on in pairs at the edges of the tiled side")]
        case .coupling:
            return [TrayItem(id: "decoupler", kind: .decoupler, name: "Decoupler", tip: "Decoupler: splits the rocket into stages"),
                    TrayItem(id: "interstage", kind: .interstage, name: "Interstage", tip: "Interstage: separates stages and houses the upper engine")]
        case .control:
            // RCS thruster kinds (RCSStyle): the quad block keeps the old "rcs" id
            return RCSStyle.allCases.map { st in
                       TrayItem(id: st == .quad ? "rcs" : "rcs." + st.rawValue, kind: .rcs, rcsStyle: st, name: st.shortName, tip: st.tip)
                   } + [
                    TrayItem(id: "rcsTank", kind: .rcsTank, name: "RCS tank", tip: "RCS tank (N₂ at 300 bar): the gas its stage's RCS thrusters fire. Drag the handles to resize. It can go inside a tank (Properties)"),
                    TrayItem(id: "gridFin", kind: .gridFin, name: "Grid fin",
                             tip: "Grid fin: folds flat on the way up, opens and steers on the way back down. Put 4 near the top of a booster")]
        case .payload:
            return [TrayItem(id: "payload", kind: .payload, name: "Payload", tip: "Payload: what you deliver to orbit. Set its mass in properties"),
                    TrayItem(id: "crewCabin", kind: .crewCabin, name: "Crew cabin",
                             tip: "Crew cabin: decks with seats, bunks, lockers and ladders. Put it on a tank for a lander. Drag the handles to resize"),
                    TrayItem(id: "window", kind: .window, name: "Window", tip: "Window: drag it onto a crew cabin"),
                    TrayItem(id: "satBus", kind: .satBus, name: "Satellite bus",
                             tip: "Satellite bus: avionics, reaction wheels, batteries and thrusters. Add solar arrays and an antenna"),
                    TrayItem(id: "solarArray", kind: .solarArray, name: "Solar array",
                             tip: "Solar array: opens in space and turns to face the Sun by itself"),
                    TrayItem(id: "antenna", kind: .antenna, name: "Antenna dish", tip: "Antenna dish: high-gain link back to Earth")]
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
        PartTile(kind: it.kind, engine: it.kind == .engine ? it.engine : nil, rcsStyle: it.rcsStyle, heatTiles: it.heatTiles,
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
                        if it.heatTiles { return }                 // the tiles land where the finger lifts
                        let over = engine.builderTrayFrame.contains(v.location)
                        engine.builderTrayDrag(it.kind, engine: it.engine, rcsStyle: it.rcsStyle, at: v.location, overTray: over)
                    }
                    .onEnded { v in
                        guard carrying == it.id else { return }
                        carrying = nil
                        if it.heatTiles {
                            if !engine.builderTrayFrame.contains(v.location) { engine.builderDropHeatTiles(at: v.location) }
                            return
                        }
                        engine.builderTrayDragEnd(overTray: engine.builderTrayFrame.contains(v.location))
                        if it.kind == .tank && it.propellant != .methalox, let sel = engine.builder.selected,
                           engine.builder.craft.part(sel)?.kind == .tank {
                            engine.builderEdit { $0.setPropellant(it.propellant) }
                        }
                    }
            )
    }

    func add(_ it: TrayItem) {
        if it.heatTiles { engine.builderTapHeatTiles(); return }
        engine.builderQuickAdd(it.kind, engine: it.engine, rcsStyle: it.rcsStyle)
        if it.kind == .tank && it.propellant != .methalox {
            engine.builderEdit { $0.setPropellant(it.propellant) }
        }
    }

    var deleteHint: some View {
        VStack(spacing: 3 * s) {
            Image(systemName: "trash").font(Theme.icon(13 * s, .light))
            Text("DROP\nTO\nDELETE").font(Theme.label(6 * s)).tracking(0.6).multilineTextAlignment(.center)
        }
        .foregroundColor(Theme.danger)
        .frame(width: Theme.railWidth * s)
        .padding(.vertical, 8 * s)
        .background(Theme.panel(Theme.cardRadius * s))
    }
}
