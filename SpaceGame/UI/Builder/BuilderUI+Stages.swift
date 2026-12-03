// BuilderUI+Stages.swift — stages and action-group panels, and the add-to-action sheet (existing actions first,
// tap = add / remove; then "New action" with suggestions).
// Depends on: BuilderUIState.stages / actions, GameEngine.builderEdit (Builder+Inspector action groups).
// Moved verbatim from BuilderUI.swift (organize pass); no behaviour change. Looks come from UI/Theme.

import SwiftUI
import UIKit

extension BuilderUI {

    // MARK: stages / actions

    var stagesPanel: some View {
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

    var actionsPanel: some View {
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

    var actionSheetCard: some View {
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
}
