import SwiftUI

// TV-1 pad panels: flight controls (right), tank telemetry + flight readout (left, collapsible), camera bar (top).
// Same cards / buttons / pills as every other screen (Theme.swift).

struct TankRow: View {
    let t: TankReadout
    @Environment(\.uiScale) private var s
    var body: some View {
        HStack(spacing: 5 * s) {
            Text(t.name).font(Theme.label(8 * s)).foregroundColor(Theme.inkSoft).frame(width: 24 * s, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) {
                    Text(String(format: "%4.1f psi", t.psi)).font(Theme.number(9.5 * s)).monospacedDigit().foregroundColor(Theme.ink)
                    Image(systemName: t.trend > 0 ? "arrow.up" : (t.trend < 0 ? "arrow.down" : "minus"))
                        .font(Theme.icon(7 * s)).foregroundColor(Theme.inkSoft)
                    if t.venting { Text("VENT").font(Theme.label(7 * s)).foregroundColor(Theme.accent) }
                }
                Text(String(format: "%.0f K liq · %.0f K ull · %3.0f%%", t.liquidK, t.ullageK, t.fillPct))
                    .font(Theme.body(7 * s)).monospacedDigit().foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 2)
            Sparkline(values: t.history).frame(width: 34 * s, height: 14 * s)
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.inkFaint)
                Capsule().fill(Theme.accent).frame(height: max(2, 18 * s * CGFloat(t.fillPct / 100)))
            }
            .frame(width: 5 * s, height: 18 * s)
        }
    }
}

struct TV1LeftPanel: View {
    @ObservedObject var ui: GameUIModel
    let maxHeight: CGFloat
    @Environment(\.uiScale) private var s
    @State private var open = true

    var body: some View {
        let t = ui.tv1
        CollapsibleCard(title: "TV-1 · " + t.phase, subtitle: t.autopilot ? "Autopilot" : "Manual", open: $open, width: 196) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 5 * s) {
                    HStack(spacing: 6 * s) {
                        StatPill(title: "Alt", value: t.altitude < 1000 ? String(format: "%.0f m", t.altitude) : GameSettings.altitude(t.altitude))
                        StatPill(title: "V/S", value: String(format: "%+.1f", t.vSpeed), tint: t.vSpeed < -8 ? Theme.warn : Theme.ink)
                    }
                    StatRow(k: "Horizontal speed", v: String(format: "%.1f m/s", t.hSpeed))
                    StatRow(k: "Target", v: String(format: "%.0f m · %03.0f°", t.lzDistance, t.lzBearing))
                    StatRow(k: "T/W · Q", v: String(format: "%.2f · %.1f kPa", t.tw, t.dynPressureKPa))
                    if let a = t.accuracy {
                        Text(String(format: "Touchdown %.1f m from target · %.1f m/s", a, t.touchdownSpeed ?? 0))
                            .font(Theme.label(8.5 * s)).foregroundColor(Theme.good).fixedSize(horizontal: false, vertical: true)
                    }
                    SectionLabel(text: "Tanks")
                    TankRow(t: t.lox)
                    TankRow(t: t.ch4)
                    StatRow(k: "Burn left · N₂", v: String(format: "%.0f s · %.0f%%", t.burnTime, t.n2Pct))
                    StatRow(k: "Margin", v: String(format: "%+.1f t", t.marginKg / 1000), tint: t.marginKg < 0 ? Theme.warn : Theme.ink)
                    // control authority: available torque vs aerodynamic disturbance
                    FuelBar(title: "Control authority", fraction: min(t.authority / 10, 1),
                            detail: t.authority > 99 ? ">99×" : String(format: "%.1f×", t.authority),
                            tint: t.authority > 2 ? Theme.good : (t.authority > 1 ? Theme.warn : Theme.danger))
                    ForEach(Array(t.warnings.suffix(3)), id: \.self) { w in
                        Text(w).font(Theme.label(8 * s)).foregroundColor(Theme.warn).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxHeight: maxHeight)
        }
        .onAppear { if maxHeight < 150 { open = false } }
    }
}

struct TV1Panel: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let maxHeight: CGFloat
    @Environment(\.uiScale) private var s
    @State private var open = true

    var body: some View {
        let t = ui.tv1
        let inFlight = t.missionTime >= 0 && t.phase != "SAFED" && t.phase != "VEHICLE LOST"
        CollapsibleCard(title: "TV-1", subtitle: "Test vehicle 1", open: $open, width: UIMetrics.panelWidth) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6 * s) {
                    if ui.tv1Autopilot {
                        // START AUTOPILOT → T-10 countdown, engine start at the right time, clamps open at T-0
                        GlowButton(title: launchTitle(t), symbol: "flame.fill", enabled: t.phase == "READY" || t.phase == "COUNTDOWN", height: 38) {
                            engine.tv1Launch()
                        }
                        .disabled(t.phase != "READY")
                    }
                    HStack(spacing: 6 * s) {
                        if !ui.tv1Autopilot {
                            SoftButton(title: "Ignite", symbol: "flame.fill", filled: true) { engine.tv1Launch() }
                        }
                        SoftButton(title: "Abort", symbol: "exclamationmark.octagon", tint: Theme.danger, filled: true) { engine.tv1Abort() }
                        SoftButton(title: "Reset", symbol: "arrow.counterclockwise") { engine.resetFlight() }
                            .disabled(inFlight).opacity(inFlight ? Theme.dimmed : 1)
                    }
                    ToggleRow(title: "Autopilot", isOn: Binding(get: { ui.tv1Autopilot }, set: { v in ui.tv1Autopilot = v; engine.tv1SetAutopilot(v) }))
                    HStack(spacing: 4 * s) {
                        Menu {
                            ForEach(FlightProfile.allCases, id: \.self) { p in
                                Button(p.rawValue) { ui.tv1Profile = p; engine.resetFlight() }
                            }
                        } label: { ValueChip(title: "Profile", value: ui.tv1Profile.rawValue) }
                        .disabled(inFlight)
                        Menu {
                            ForEach(TestScenario.allCases, id: \.self) { sc in
                                Button(sc.rawValue) { ui.tv1Scenario = sc; engine.resetFlight() }
                            }
                        } label: { ValueChip(title: "Scenario", value: ui.tv1Scenario.rawValue) }
                        .disabled(inFlight)
                    }
                    Button {
                        Haptics.tap()
                        ui.tv1LandAtPad.toggle()
                        engine.resetFlight()
                    } label: { ValueChip(title: "Land on", value: ui.tv1LandAtPad ? "Launch pad" : "Landing zone") }
                    .disabled(inFlight || ui.tv1Profile == .hover)
                    if !ui.tv1Autopilot {
                        SliderRow(title: "Throttle", valueText: String(format: "%.0f%%", ui.throttle * 100), value: $ui.throttle, range: 0.4...1.0)
                        HStack(spacing: 6 * s) {
                            SoftButton(title: "Engine on", symbol: "flame", filled: true) { engine.tv1EngineStart() }
                            SoftButton(title: "Cut", symbol: "stop.fill", tint: Theme.danger, filled: true) { engine.tv1EngineStop() }
                        }
                        ToggleRow(title: "Attitude hold", isOn: $ui.tv1AssistAttitude)
                        ToggleRow(title: "Hover hold", isOn: $ui.tv1AssistHover)
                        ToggleRow(title: "Translate (RCS)", isOn: $ui.tv1Translate)
                    }
                }
            }
            .frame(maxHeight: maxHeight)
        }
        .onAppear { if maxHeight < 150 { open = false } }
    }

    private func launchTitle(_ t: TV1Telemetry) -> String {
        if t.phase == "COUNTDOWN", let c = t.countdown { return String(format: "T-%02.0f", (-c).rounded(.up)) }
        if t.phase == "ENGINE START" { return "ENGINE START" }
        return "START AUTOPILOT"
    }
}

/// Camera selection: MAIN (follow/orbit) and the vehicle's mounted cameras (the shared SegmentedPills on a card).
struct CameraBar: View {
    @ObservedObject var ui: GameUIModel
    @Environment(\.uiScale) private var s
    var body: some View {
        if ui.cameraNames.count > 1 {
            SegmentedPills(options: ui.cameraNames, selected: ui.cameraMode) { i in ui.cameraMode = i }
                .frame(width: min(CGFloat(ui.cameraNames.count) * 58 * s, 340 * s))
                .background(Capsule().fill(Theme.card).shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 2 * s))
        }
    }
}
