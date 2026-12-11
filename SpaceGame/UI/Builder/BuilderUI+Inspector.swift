// BuilderUI+Inspector.swift — PART PROPERTIES panel for the selected part: collapsible sections, tank and engine
// sections (propellant, engine model SL / vac, gimbal, skirts, finish, height / diameter) with live-edit undo.
// Depends on: BuilderUIState.selected, GameEngine.builderEdit, Prop* widgets (Theme/Components/Rails.swift).
// Moved verbatim from BuilderUI.swift (organize pass); no behaviour change. Looks come from UI/Theme.

import SwiftUI
import UIKit

extension BuilderUI {

    // MARK: PART PROPERTIES

    var propsPanel: some View {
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

    @ViewBuilder func properties(_ p: CraftPart) -> some View {
        // header: name, mass, stage, activation group
        HStack(spacing: 6 * s) {
            PartGlyph(kind: p.kind, engine: p.engine, rcsStyle: p.rcsStyle).frame(width: 22 * s, height: 22 * s)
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
        if p.kind == .rcsTank {
            PropSection("RCS tank") {
                PropToggle(title: "Inside the tank", isOn: p.inside ?? false,
                           tip: "Mount it inside the tank it sits on, hidden from outside") { on in
                    engine.builderEdit { $0.setInside(on) }
                }
            }
        }
        if p.kind == .rcs {
            let st: RCSStyle = p.rcsKind
            PropSection("RCS thrusters") {
                PropStepper(title: "Kind", value: st.shortName, tip: st.tip) { d in
                    let all = RCSStyle.allCases
                    let i: Int = all.firstIndex(of: st) ?? 0
                    let n = all.count
                    engine.builderEdit { $0.setRCSStyle(all[((i + d) % n + n) % n]) }
                }
                PropRow(k: "Nozzles", v: "\(st.portCount) × \(String(format: "%.1f", st.force / 1000)) kN")
                PropRow(k: "Propellant", v: st == .biprop ? "Hypergolic · Isp \(Int(st.isp)) s" : "N₂ cold gas · Isp \(Int(st.isp)) s",
                        tip: "Draws its stage's RCS tank. Higher Isp makes the same tank last longer")
            }
        }
        if p.kind == .crewCabin {
            PropSection("Crew cabin") {
                PropRow(k: "Decks", v: "\(p.cabinDecks)", tip: "Each deck has seats, bunks and lockers; ladders join them")
                PropRow(k: "Pressurised volume", v: String(format: "%.0f m³", p.cabinVolume))
                PropRow(k: "Windows", v: "Drag Window parts onto the cabin")
            }
        }
        if p.kind.tileable {
            PropSection("Heat shield tiles") {
                PropToggle(title: "Tiles on this part", isOn: p.tiles != nil,
                           tip: "Heat tiles cover one side of the whole rocket. Switch this part's tiles off or back on") { on in
                    engine.builderEdit { $0.setPartTiles(on) }
                }
                if let hs = b.heatShield {
                    PropStepper(title: "Tiled side", value: Craft.sideName(hs.azimuth),
                                tip: "Turn the tiled side round the rocket, 15° a step. Every tiled part follows") { d in
                        engine.builderEdit { $0.rotateHeatShield(Double(d) * 15) }
                    }
                    let arcs: [Double] = HeatShieldSide.arcChoices
                    let ai: Int = arcs.indices.min { abs(arcs[$0] - hs.arc) < abs(arcs[$1] - hs.arc) } ?? 1
                    PropStepper(title: "Wraps round", value: "\(hs.arcDegrees)°",
                                tip: "How far round the rocket the tiles reach. 180° is half the hull, like a belly-flop ship") { d in
                        let n = arcs.count
                        engine.builderEdit { $0.setHeatShieldArc(arcs[((ai + d) % n + n) % n]) }
                    }
                    if p.tiles != nil {
                        PropRow(k: "Tile mass", v: GameSettings.mass(p.tileMass),
                                tip: "Hex silica tiles, ~4.5 cm thick. The tiled side survives ~1,950 K on entry, bare steel ~1,450 K")
                    }
                    SoftButton(title: "Remove all tiles", symbol: "trash", tint: Theme.danger) {
                        engine.builderEdit { $0.removeHeatShield() }
                    }
                } else {
                    PropRow(k: "Tiles", v: "Drop Heat tiles on one side")
                }
            }
        }
        if p.kind == .catchPin, let plan = b.catchPlan {
            PropSection("Tower catch") {
                PropRow(k: "Catch", v: plan.tipsOver ? "Tips over" : "Upright", tint: plan.tipsOver ? Theme.danger : Theme.good, tip: plan.summary)
            }
        }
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
            PropToggle(title: "Header tank", isOn: p.headerTank ?? false,
                       tip: "Landing header tank: kept settled, used last — the engines switch to it for a landing burn") { on in
                engine.builderEdit { $0.setHeaderTank(on) }
            }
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
}
