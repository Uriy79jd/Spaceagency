import SwiftUI

// StandEnginePicker.swift — the test stand's engine editor: every engine the game flies, picked for the McGregor
// stand. Opens from the parts tray ("Change") or when Pot taps the test stand building (GameEngine.standTap).
// Picking an engine makes it the one the tray drags onto the stand; an engine already mounted is swapped in place
// while the stand is safed (GameEngine.setStandEngine).

struct StandEnginePicker: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let maxHeight: CGFloat
    @Environment(\.uiScale) private var s

    var body: some View {
        let busy = ui.running || ui.starting
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 6 * s) {
                HStack {
                    CardTitle(text: "Test stand engine")
                    Spacer()
                    Button { Haptics.tap(); ui.showStandPicker = false } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 15 * s)).foregroundColor(Theme.inkSoft)
                    }
                }
                Text(busy ? "Shut the engine down to swap it." : "Pick an engine to fire on the stand.")
                    .font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5 * s) {
                        ForEach(EngineModel.allCases) { m in row(m, busy: busy) }
                    }
                }
                .frame(maxHeight: maxHeight)
            }
            .frame(width: UIMetrics.panelWidth * s, alignment: .leading)
        }
    }

    private func row(_ m: EngineModel, busy: Bool) -> some View {
        let picked = ui.standEngine == m
        return Button {
            Haptics.tap()
            engine.setStandEngine(m)
            ui.showStandPicker = false
        } label: {
            HStack(spacing: 7 * s) {
                PartGlyph(kind: .engine, engine: m).frame(width: 22 * s, height: 28 * s)
                VStack(alignment: .leading, spacing: 1 * s) {
                    Text(m.name).font(Theme.title(9.5 * s)).foregroundColor(Theme.ink)
                    Text(m.propellant.name + (m.vacuumOptimised ? " · vacuum" : " · sea level"))
                        .font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft)
                }
                Spacer(minLength: 2)
                VStack(alignment: .trailing, spacing: 1 * s) {
                    Text(GameSettings.force(m.vacuumOptimised ? m.vacuumThrust : m.seaLevelThrust))
                        .font(Theme.number(8.5 * s)).monospacedDigit().foregroundColor(Theme.ink)
                    Text(String(format: "%.1f m tall", m.def.heightM))
                        .font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft)
                }
            }
            .padding(.horizontal, 6 * s)
            .padding(.vertical, 4 * s)
            .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
                .fill(picked ? Theme.accentWash : Theme.cardStrong))
            .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
                .stroke(picked ? Theme.accent : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .disabled(busy && !picked)
        .opacity(busy && !picked ? Theme.dimmed : 1)
    }
}
