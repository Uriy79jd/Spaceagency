import SwiftUI
import UIKit

// Test-stand panels (right side): parts tray with the picked engine (StandEnginePicker), the engine control card, telemetry. Same cards,
// buttons, pills and type as the builder and the flight HUD (Theme.swift).

struct PartsTray: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s
    @State private var dragOffset: CGSize = .zero

    var body: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 7 * s) {
                CardTitle(text: "Engines")
                if ui.enginePlaced {
                    VStack(alignment: .leading, spacing: 6 * s) {
                        Text(ui.standEngine.name + " is on the stand").font(Theme.title(10 * s)).foregroundColor(Theme.ink)
                        Text("Tap the engine to open its controls.").font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6 * s) {
                            SoftButton(title: "Controls", symbol: "slider.horizontal.3", filled: true) { ui.engineSelected = true }
                            SoftButton(title: "Remove", symbol: "trash", tint: Theme.danger) { engine.removeEngine() }
                                .disabled(ui.running || ui.starting)
                                .opacity(ui.running || ui.starting ? Theme.dimmed : 1)
                        }
                        SoftButton(title: "Swap engine", symbol: "arrow.triangle.2.circlepath") { ui.showStandPicker = true }
                            .disabled(ui.running || ui.starting)
                            .opacity(ui.running || ui.starting ? Theme.dimmed : 1)
                    }
                } else {
                    VStack(spacing: 4 * s) {
                        PartGlyph(kind: .engine, engine: ui.standEngine).frame(width: 46 * s, height: 56 * s)
                        Text(ui.standEngine.name.uppercased()).font(Theme.title(10 * s)).foregroundColor(Theme.ink)
                        Text(ui.standEngine.vacuumOptimised
                             ? GameSettings.force(ui.standEngine.vacuumThrust) + " vacuum"
                             : GameSettings.force(ui.standEngine.seaLevelThrust) + " sea level")
                            .font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(6 * s)
                    .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
                        .fill(ui.dragging ? Theme.accentWash : Theme.cardStrong)
                        .shadow(color: Theme.shadow, radius: 3 * s, x: 0, y: 1.5 * s))
                    .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
                        .stroke(ui.dragging ? Theme.accent : Color.clear, lineWidth: 2))
                    .offset(dragOffset)
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .global)
                            .onChanged { v in
                                dragOffset = v.translation
                                engine.dragUpdate(v.location)
                            }
                            .onEnded { v in
                                let screenW = UIScreen.main.bounds.width
                                engine.dragEnd(v.location, overTray: v.location.x > screenW - 240)
                                dragOffset = .zero
                            }
                    )
                    .onTapGesture { Haptics.tap(); engine.quickPlace() }
                    Text(ui.dragging ? (ui.dragSnaps ? "Release to mount on the stand" : "Drag onto the test stand") : "Drag onto the stand, or tap to place")
                        .font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
                    SoftButton(title: "Other engines", symbol: "list.bullet") { ui.showStandPicker = true }
                }
            }
            .frame(width: UIMetrics.panelWidth * s, alignment: .leading)
        }
    }
}

/// The stand engine's control card (header = the same part card header as the builder inspector).
struct EnginePanel: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s
    @State private var showDetails = false
    @State private var open = true
    let maxHeight: CGFloat

    var body: some View {
        let busy = ui.running || ui.starting
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 6 * s) {
                PartCardHeader(kind: .engine, engine: ui.standEngine, title: ui.standEngine.name, subtitle: ui.telemetry.phase.capitalized,
                               open: $open) { ui.engineSelected = false }
                if open {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 6 * s) { controls(busy) }
                    }
                    .frame(maxHeight: maxHeight)
                }
            }
            .frame(width: UIMetrics.panelWidth * s, alignment: .leading)
        }
        .onAppear { if maxHeight < 200 { open = false } }
    }

    @ViewBuilder private func controls(_ busy: Bool) -> some View {
        HStack(spacing: 6 * s) {
            SoftButton(title: "Start", symbol: "flame.fill", filled: true) { engine.start() }
                .disabled(busy).opacity(busy ? Theme.dimmed : 1)
            SoftButton(title: "Shutdown", symbol: "stop.fill", tint: Theme.danger, filled: true) { engine.shutdown() }
                .disabled(!busy).opacity(busy ? 1 : Theme.dimmed)
        }
        SectionLabel(text: "Faults")
        HStack(spacing: 6 * s) {
            // engine-rich: methane side starved, hot oxygen eats the copper liner (green flame)
            SoftButton(title: "Starve CH4", symbol: "drop.triangle", tint: Theme.danger) { engine.starveMethane() }
            // fuel-rich: LOX side starved (orange, sooty, smoky flame)
            SoftButton(title: "Starve LOX", symbol: "drop.triangle.fill", tint: Theme.danger) { engine.starveLox() }
        }
        HStack(spacing: 6 * s) {
            SoftButton(title: "Hard start", symbol: "burst", tint: Theme.warn) { engine.armHardStart() }
                .disabled(busy).opacity(busy ? Theme.dimmed : 1)
            SoftButton(title: "No light", symbol: "xmark.circle", tint: Theme.warn) { engine.armFailedIgnition() }
                .disabled(busy).opacity(busy ? Theme.dimmed : 1)
        }
        HStack(spacing: 6 * s) {
            SoftButton(title: "Refill", symbol: "arrow.clockwise") { engine.refillRunTank() }
                .disabled(busy).opacity(busy ? Theme.dimmed : 1)
            if !ui.standFault.isEmpty {
                Text(ui.standFault).font(Theme.label(8 * s)).foregroundColor(Theme.warn)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        StatRow(k: "CH4 · O/F", v: String(format: "%.0f%% · %.1f", ui.telemetry.ch4Pct, ui.telemetry.mixtureRatio))
        if !ui.telemetry.warning.isEmpty {
            Text(ui.telemetry.warning).font(Theme.label(8 * s))
                .foregroundColor(ui.telemetry.engineRich > 0.15 ? Theme.good : Theme.warn)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        SliderRow(title: "Throttle", valueText: String(format: "%.0f%%", ui.throttle * 100), value: $ui.throttle, range: 0.4...1.0)
            .onChange(of: ui.throttle) { _, v in engine.setThrottle(v) }
        ToggleRow(title: "Gimbal mode", isOn: $ui.gimbalMode)
        if ui.gimbalMode {
            SectionLabel(text: "Test pattern")
            SegmentedPills(options: GimbalPattern.allCases.map { $0.rawValue },
                           selected: GimbalPattern.allCases.firstIndex(of: ui.gimbalPattern) ?? 0) { i in
                ui.gimbalPattern = GimbalPattern.allCases[i]
            }
        }
        Button {
            Haptics.tap()
            withAnimation(Theme.spring) { showDetails.toggle() }
        } label: {
            HStack {
                SectionLabel(text: showDetails ? "Hide telemetry" : "Telemetry")
                Spacer()
                Image(systemName: showDetails ? "chevron.up" : "chevron.down").font(Theme.icon(9 * s)).foregroundColor(Theme.inkSoft)
            }
            .frame(minHeight: 32).contentShape(Rectangle())
        }
        if showDetails { TelemetryList(t: ui.telemetry) }
    }
}

struct TelemetryList: View {
    let t: Telemetry
    @Environment(\.uiScale) private var s
    var body: some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            row("Chamber pressure", String(format: "%.0f bar", t.chamberPressureBar))
            row("Thrust", GameSettings.force(t.thrustKN * 1000), "\(StandHUD.grouped(t.thrustLbf)) lbf")
            row("Specific impulse", String(format: "%.0f s", t.isp))
            row("Mass flow", String(format: "%.0f kg/s", t.massFlow), String(format: "LOX %.0f · CH4 %.0f", t.oxFlow, t.fuelFlow))
            row("Turbopumps", String(format: "%.0f / %.0f rpm", t.oxRPM, t.fuelRPM), "ox / fuel")
            row("Exit / ambient p", String(format: "%.2f bar / %@", t.exitPressureBar, Self.pressure(t.ambientPressurePa)))
            row("Nozzle flow", t.expansionState)
            row("Shock spacing", t.shockSpacing > 0 && t.engineState == 2 ? String(format: "%.1f m", t.shockSpacing) : "—")
            row("Nozzle wall", String(format: "%.0f K", t.nozzleTempK))
            row("Pad surface", String(format: "%.0f K", t.padTempK))
            row("Gimbal", String(format: "P %+.1f° · Y %+.1f°", t.gimbalPitchDeg, t.gimbalYawDeg))
            row("Side force", GameSettings.force(t.sideForceKN * 1000), "\(StandHUD.grouped(t.sideForceLbf)) lbf")
        }
    }

    static func pressure(_ pa: Double) -> String {
        if pa <= 0 { return "vacuum" }
        if pa >= 1000 { return String(format: "%.2f bar", pa / 1e5) }
        if pa >= 1 { return String(format: "%.1f Pa", pa) }
        return String(format: "%.1e Pa", pa)
    }

    private func row(_ k: String, _ v: String, _ sub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            StatRow(k: k, v: v)
            if let su = sub {
                Text(su).font(Theme.body(7.5 * s)).foregroundColor(Theme.inkSoft).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

/// Altitude slider on the stand (0 → 120 km, top = vacuum): the shared VerticalSlider.
struct AltitudeSlider: View {
    @Binding var value: Double
    var height: CGFloat = 96
    var body: some View {
        let av = GameUIModel.altitude(forSlider: value)
        let alt: Double = av.0
        let vac: Bool = av.1
        VerticalSlider(title: "Altitude", value: $value,
                       valueText: vac ? "VAC" : GameSettings.altitude(alt), topLabel: "VAC", bottomLabel: "SL", height: height)
    }
}

/// Gimbal stick for the stand / TV-1 manual flight: the shared Joystick.
struct GimbalJoystick: View {
    let onChange: (SIMD2<Double>) -> Void
    var body: some View { Joystick(title: "Gimbal", onChange: onChange) }
}
